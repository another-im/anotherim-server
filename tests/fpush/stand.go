// The stand-ins tests/push-fpush.sh runs beside fpush, in its container:
//
//   - Apple's and Google's push services on 443 (/etc/hosts sends their names
//     here), a line of /log/pushes for each push: `apns TOKEN STATUS HEADERS
//     BODY`, `fcm TOKEN STATUS BODY`. A token with "dead" in it is answered
//     as one the service no longer knows; one with "busy" is refused the
//     first time as by a service that is down, and taken after that;
//   - a pipe between fpush and its server's component port, COMPONENT
//     (HOST:PORT), on 15347: what the server says to fpush is /log/given, what
//     fpush answers /log/answered, as on the wire, an iq a line.
package main

import (
	"bytes"
	"crypto/tls"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"strings"
	"sync"
)

var mu sync.Mutex

func write(file, line string) {
	mu.Lock()
	defer mu.Unlock()
	f, err := os.OpenFile("/log/"+file, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	if err != nil {
		log.Fatal(err)
	}
	defer f.Close()
	fmt.Fprintln(f, strings.ReplaceAll(line, "\n", " "))
}

var busy sync.Map

// status is 200, "dead" or "busy" for a token.
func status(token string) string {
	if strings.Contains(token, "dead") {
		return "dead"
	}
	if _, again := busy.LoadOrStore(token, true); strings.Contains(token, "busy") && !again {
		return "busy"
	}
	return "200"
}

func answer(w http.ResponseWriter, code int, body string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	io.WriteString(w, body)
}

func apple(w http.ResponseWriter, r *http.Request) {
	body, _ := io.ReadAll(r.Body)
	token := strings.TrimPrefix(r.URL.Path, "/3/device/")
	st := status(token)
	cert := "no-certificate"
	if len(r.TLS.PeerCertificates) > 0 {
		cert = r.TLS.PeerCertificates[0].Subject.CommonName
	}
	write("pushes", fmt.Sprintf("apns %s %s topic=%s type=%s priority=%s by=%s %s", token, st,
		r.Header.Get("apns-topic"), r.Header.Get("apns-push-type"), r.Header.Get("apns-priority"), cert, body))
	switch st {
	case "dead":
		answer(w, 410, `{"reason":"Unregistered","timestamp":1}`)
	case "busy":
		answer(w, 503, `{"reason":"ServiceUnavailable"}`)
	}
}

func google(w http.ResponseWriter, r *http.Request) {
	body, _ := io.ReadAll(r.Body)
	var m struct{ Message struct{ Token string } }
	json.Unmarshal(body, &m)
	st := status(m.Message.Token)
	write("pushes", fmt.Sprintf("fcm %s %s %s", m.Message.Token, st, body))
	detail := `{"error":{"code":%d,"message":"m","status":"%s","details":[{"@type":"type.googleapis.com/google.firebase.fcm.v1.FcmError","errorCode":"%s"}]}}`
	switch st {
	case "dead":
		answer(w, 404, fmt.Sprintf(detail, 404, "NOT_FOUND", "UNREGISTERED"))
	case "busy":
		answer(w, 503, fmt.Sprintf(detail, 503, "UNAVAILABLE", "UNAVAILABLE"))
	default:
		answer(w, 200, `{"name":"projects/test/messages/1"}`)
	}
}

func serve(w http.ResponseWriter, r *http.Request) {
	switch {
	case strings.HasSuffix(r.Host, "push.apple.com"):
		apple(w, r)
	case r.Host == "oauth2.googleapis.com":
		answer(w, 200, `{"access_token":"test","token_type":"Bearer","expires_in":3600}`)
	default:
		google(w, r)
	}
}

// pipe copies from to to and writes what passes to file, a line for each iq.
func pipe(to, from net.Conn, file string) {
	defer to.Close()
	var held []byte
	buf := make([]byte, 65536)
	for {
		n, err := from.Read(buf)
		if n > 0 {
			to.Write(buf[:n])
			held = append(held, buf[:n]...)
			for i := bytes.Index(held, []byte("</iq>")); i >= 0; i = bytes.Index(held, []byte("</iq>")) {
				write(file, string(held[:i+5]))
				held = held[i+5:]
			}
			if bytes.HasSuffix(held, []byte(">")) {
				write(file, string(held))
				held = nil
			}
		}
		if err != nil {
			write(file, string(held)+" [closed]")
			return
		}
	}
}

func main() {
	server := os.Getenv("COMPONENT")
	l, err := net.Listen("tcp", "127.0.0.1:15347")
	if err != nil {
		log.Fatal(err)
	}
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				log.Fatal(err)
			}
			s, err := net.Dial("tcp", server)
			if err != nil {
				c.Close()
				continue
			}
			go pipe(c, s, "given")
			go pipe(s, c, "answered")
		}
	}()
	srv := &http.Server{Addr: "127.0.0.1:443", Handler: http.HandlerFunc(serve)}
	srv.TLSConfig = &tls.Config{ClientAuth: tls.RequestClientCert}
	log.Fatal(srv.ListenAndServeTLS("/rig/services.crt", "/rig/services.key"))
}
