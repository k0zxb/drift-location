package main

// #include <stdint.h>
import "C"

import "unsafe"

var shared endpoint

//export drift_wg_start
func drift_wg_start(private, clientPublic *C.uint8_t, port C.uint16_t) C.int32_t {
	if private == nil || clientPublic == nil {
		return 1
	}
	p := *(*[32]byte)(unsafe.Pointer(private))
	c := *(*[32]byte)(unsafe.Pointer(clientPublic))
	if shared.start(p, c, uint16(port)) != nil {
		return 2
	}
	return 0
}

//export drift_wg_connected
func drift_wg_connected() C.int32_t {
	if shared.connected() {
		return 1
	}
	return 0
}

func main() {}
