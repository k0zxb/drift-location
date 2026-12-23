package main

import (
	"bytes"
	"crypto/ecdh"
	"crypto/rand"
	"fmt"
	"io"
	"net"
	"net/netip"
	"testing"
	"time"

	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

// Plays the phone: a second WireGuard device with its own TCP stack, using the same
// settings as the exported profile. It connects to 10.7.0.1 and must reach itself.
func TestPhoneReachesItself(t *testing.T) {
	const port = 52917
	server, _ := ecdh.X25519().GenerateKey(rand.Reader)
	client, _ := ecdh.X25519().GenerateKey(rand.Reader)

	var e endpoint
	if err := e.start([32]byte(server.Bytes()), [32]byte(client.PublicKey().Bytes()), port); err != nil {
		t.Fatal(err)
	}
	if e.connected() {
		t.Fatal("connected before any handshake")
	}

	nic, stack, err := netstack.CreateNetTUN([]netip.Addr{netip.MustParseAddr("10.7.0.10")}, nil, 1280)
	if err != nil {
		t.Fatal(err)
	}
	phone := device.NewDevice(nic, conn.NewDefaultBind(), device.NewLogger(device.LogLevelError, "phone "))
	defer phone.Close()
	if err := phone.IpcSet(fmt.Sprintf(
		"private_key=%x\npublic_key=%x\nallowed_ip=10.7.0.1/32\nendpoint=127.0.0.1:%d\npersistent_keepalive_interval=15\n",
		client.Bytes(), server.PublicKey().Bytes(), port)); err != nil {
		t.Fatal(err)
	}
	if err := phone.Up(); err != nil {
		t.Fatal(err)
	}

	listener, err := stack.ListenTCP(&net.TCPAddr{Port: 49152})
	if err != nil {
		t.Fatal(err)
	}
	sources := make(chan string, 4)
	go func() {
		for {
			c, err := listener.Accept()
			if err != nil {
				return
			}
			sources <- c.RemoteAddr().(*net.TCPAddr).IP.String()
			go func() { io.Copy(c, c); c.Close() }()
		}
	}()

	exchange := func(size int) {
		t.Helper()
		c, err := stack.DialTCP(&net.TCPAddr{IP: net.IPv4(10, 7, 0, 1), Port: 49152})
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
		c.SetDeadline(time.Now().Add(20 * time.Second))
		sent := make([]byte, size)
		rand.Read(sent)
		go c.Write(sent)
		got := make([]byte, size)
		if _, err := io.ReadFull(c, got); err != nil {
			t.Fatal(err)
		}
		if !bytes.Equal(sent, got) {
			t.Fatal("data changed in transit")
		}
		if from := <-sources; from != "10.7.0.1" {
			t.Fatalf("connection came from %s", from)
		}
	}

	exchange(4 << 20) // roughly the traffic pattern of a developer image upload
	if !e.connected() {
		t.Fatal("not reported as connected")
	}
}

func TestSocketIsReplacedAfterSuspension(t *testing.T) {
	b := &localBind{}
	receivers, port, err := b.Open(0)
	if err != nil {
		t.Fatal(err)
	}
	received := make(chan error, 1)
	go func() {
		_, err := receivers[0]([][]byte{make([]byte, 100)}, make([]int, 1), make([]conn.Endpoint, 1))
		received <- err
	}()
	b.current().Close() // what iOS does to a suspended app's socket

	sender, _ := net.Dial("udp4", fmt.Sprintf("127.0.0.1:%d", port))
	deadline := time.After(5 * time.Second)
	for {
		sender.Write([]byte("hello"))
		select {
		case err := <-received:
			if err != nil {
				t.Fatal(err)
			}
			b.Close()
			return
		case <-deadline:
			t.Fatal("socket never recovered")
		case <-time.After(50 * time.Millisecond):
		}
	}
}

func TestOnlyReflectsItsOwnTraffic(t *testing.T) {
	p := make([]byte, 20)
	p[0], p[3] = 0x45, 20
	copy(p[12:], phoneIP[:])
	copy(p[16:], peerIP[:])
	if reflect(p) == nil {
		t.Fatal("dropped a valid packet")
	}
	p[19] = 9
	if reflect(p) != nil || reflect(nil) != nil || reflect(p[:10]) != nil {
		t.Fatal("reflected a packet that isn't ours")
	}
}
