// weknora-host-bridge forwards TCP connections from one listen address to
// another. It is used on Linux to make a loopback-only host service (for
// example LM Studio on 127.0.0.1:1234) reachable from Docker containers via
// the Docker host gateway address.
package main

import (
	"flag"
	"io"
	"log"
	"net"
	"sync"
	"time"
)

func copyHalf(dst, src net.Conn, wg *sync.WaitGroup) {
	defer wg.Done()
	_, _ = io.Copy(dst, src)
	if tcp, ok := dst.(*net.TCPConn); ok {
		_ = tcp.CloseWrite()
	}
}

func relay(client net.Conn, target string) {
	defer client.Close()
	server, err := net.DialTimeout("tcp", target, 5*time.Second)
	if err != nil {
		log.Printf("bridge dial %s: %v", target, err)
		return
	}
	defer server.Close()
	var wg sync.WaitGroup
	wg.Add(2)
	go copyHalf(server, client, &wg)
	go copyHalf(client, server, &wg)
	wg.Wait()
}

func main() {
	listen := flag.String("listen", "127.0.0.1:1234", "TCP address to listen on")
	target := flag.String("target", "127.0.0.1:1234", "TCP address to forward to")
	flag.Parse()

	ln, err := net.Listen("tcp", *listen)
	if err != nil {
		log.Fatalf("listen %s: %v", *listen, err)
	}
	defer ln.Close()
	log.Printf("weknora-host-bridge listening on %s -> %s", *listen, *target)
	for {
		conn, err := ln.Accept()
		if err != nil {
			log.Fatalf("accept: %v", err)
		}
		go relay(conn, *target)
	}
}
