// Package main is a tiny in-app WireGuard endpoint.
//
// The WireGuard app on the same phone sends packets for 10.7.0.1 here. Each one goes straight
// back with its source and destination swapped, so the phone sees a connection to itself
// arriving from another address. Swapping the two leaves IP, TCP and UDP checksums valid.
package main

import (
	"encoding/binary"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun"
)

const mtu = 1420

var (
	phoneIP = [4]byte{10, 7, 0, 10} // the WireGuard interface
	peerIP  = [4]byte{10, 7, 0, 1}  // the address Drift connects to
	local   = netip.MustParseAddr("127.0.0.1")
)

func reflect(p []byte) []byte {
	if len(p) < 20 || p[0]>>4 != 4 || int(binary.BigEndian.Uint16(p[2:])) != len(p) ||
		[4]byte(p[12:16]) != phoneIP || [4]byte(p[16:20]) != peerIP {
		return nil
	}
	out := append([]byte(nil), p...)
	copy(out[12:], peerIP[:])
	copy(out[16:], phoneIP[:])
	return out
}

// mirror is the in-memory network interface behind the WireGuard endpoint.
type mirror struct {
	packets chan []byte
	events  chan tun.Event
	done    chan struct{}
	once    sync.Once
}

func newMirror() *mirror {
	return &mirror{packets: make(chan []byte, 512), events: make(chan tun.Event), done: make(chan struct{})}
}

func (m *mirror) Read(bufs [][]byte, sizes []int, offset int) (int, error) {
	select {
	case <-m.done:
		return 0, os.ErrClosed
	case p := <-m.packets:
		sizes[0] = copy(bufs[0][offset:], p)
		return 1, nil
	}
}

func (m *mirror) Write(bufs [][]byte, offset int) (int, error) {
	for _, b := range bufs {
		if p := reflect(b[offset:]); p != nil {
			select {
			case m.packets <- p:
			default: // Full: drop it and let TCP resend.
			}
		}
	}
	return len(bufs), nil
}

func (m *mirror) Close() error {
	m.once.Do(func() { close(m.done); close(m.events) })
	return nil
}
func (m *mirror) Events() <-chan tun.Event { return m.events }
func (*mirror) File() *os.File             { return nil }
func (*mirror) MTU() (int, error)          { return mtu, nil }
func (*mirror) Name() (string, error)      { return "drift", nil }
func (*mirror) BatchSize() int             { return 1 }

// localBind listens on 127.0.0.1 only, so nothing outside the phone can reach it.
// iOS can kill sockets of a suspended app, so a broken one is replaced on the same port.
type localBind struct {
	mu   sync.Mutex
	sock *net.UDPConn
	port uint16
}

func listen(port uint16) (*net.UDPConn, error) {
	return net.ListenUDP("udp4", net.UDPAddrFromAddrPort(netip.AddrPortFrom(local, port)))
}

func (b *localBind) current() *net.UDPConn {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.sock
}

func (b *localBind) Open(port uint16) ([]conn.ReceiveFunc, uint16, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.sock != nil {
		return nil, 0, conn.ErrBindAlreadyOpen
	}
	s, err := listen(port)
	if err != nil {
		return nil, 0, err
	}
	b.sock = s
	b.port = s.LocalAddr().(*net.UDPAddr).AddrPort().Port()
	return []conn.ReceiveFunc{b.receive}, b.port, nil
}

func (b *localBind) receive(packets [][]byte, sizes []int, eps []conn.Endpoint) (int, error) {
	for {
		s := b.current()
		if s == nil {
			return 0, net.ErrClosed
		}
		n, from, err := s.ReadFromUDPAddrPort(packets[0])
		if err == nil {
			sizes[0] = n
			eps[0] = &conn.StdNetEndpoint{AddrPort: from}
			return 1, nil
		}
		b.replace(s)
	}
}

func (b *localBind) replace(broken *net.UDPConn) {
	b.mu.Lock()
	if b.sock != broken { // Closed on purpose, or already replaced.
		b.mu.Unlock()
		return
	}
	broken.Close()
	fresh, err := listen(b.port)
	if err == nil {
		b.sock = fresh
	}
	b.mu.Unlock()
	if err != nil {
		time.Sleep(250 * time.Millisecond)
	}
}

func (b *localBind) Close() error {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.sock == nil {
		return nil
	}
	err := b.sock.Close()
	b.sock = nil
	return err
}

func (b *localBind) Send(packets [][]byte, ep conn.Endpoint) error {
	to, ok := ep.(*conn.StdNetEndpoint)
	if !ok {
		return conn.ErrWrongEndpointType
	}
	s := b.current()
	if s == nil {
		return net.ErrClosed
	}
	for _, p := range packets {
		if _, err := s.WriteToUDPAddrPort(p, to.AddrPort); err != nil {
			return err
		}
	}
	return nil
}

func (*localBind) ParseEndpoint(s string) (conn.Endpoint, error) {
	a, err := netip.ParseAddrPort(s)
	if err != nil || a.Addr() != local {
		return nil, errors.New("not a local endpoint")
	}
	return &conn.StdNetEndpoint{AddrPort: a}, nil
}
func (*localBind) SetMark(uint32) error { return nil }
func (*localBind) BatchSize() int       { return 1 }

type endpoint struct {
	mu  sync.Mutex
	dev *device.Device
}

func (e *endpoint) start(private, clientPublic [32]byte, port uint16) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.dev != nil {
		return nil
	}
	d := device.NewDevice(newMirror(), &localBind{}, device.NewLogger(device.LogLevelSilent, ""))
	err := d.IpcSet(fmt.Sprintf("private_key=%x\nlisten_port=%d\npublic_key=%x\nallowed_ip=10.7.0.10/32\n",
		private, port, clientPublic))
	if err == nil {
		err = d.Up()
	}
	if err != nil {
		d.Close()
		return err
	}
	e.dev = d
	return nil
}

// connected reports a handshake recent enough for the session to still be valid.
func (e *endpoint) connected() bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.dev == nil {
		return false
	}
	state, err := e.dev.IpcGet()
	if err != nil {
		return false
	}
	for _, line := range strings.Split(state, "\n") {
		if value, ok := strings.CutPrefix(line, "last_handshake_time_sec="); ok {
			seconds, _ := strconv.ParseInt(value, 10, 64)
			return seconds > 0 && time.Since(time.Unix(seconds, 0)) < device.RejectAfterTime
		}
	}
	return false
}
