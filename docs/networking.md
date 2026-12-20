# Networking

Real outputs referenced here are in [`docs/evidence/05-network.txt`](evidence/05-network.txt),
[`04-nginx.txt`](evidence/04-nginx.txt) and [`06-firewall.txt`](evidence/06-firewall.txt)
(created by `sudo ./scripts/collect_evidence.sh`).

## 1. Addresses in this deployment

Observed with `ip -br addr` and `ip route` on the guest:

| Item | Value | Meaning |
|---|---|---|
| Guest interface | `enp0s8` `10.0.2.15/24` | VirtualBox NAT network, private address |
| Default gateway | `10.0.2.2` | the VirtualBox NAT engine (stands in for the Mac) |
| IPv6 | `fd17:625c:…` (ULA), `fe80::…` | private/unique-local and link-local only |
| Loopback | `127.0.0.1`, `::1` | Gunicorn listens here only |
| DNS stub | `127.0.0.53` (systemd-resolved) | forwards to the DNS server VirtualBox provides |

### Public vs private IP

* **Private** ranges (RFC 1918): `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`. They are
  not routed on the Internet. `10.0.2.15` is private, so nobody on the Internet can connect to
  the VM directly.
* **Public** IP: the address the ISP assigns to the home/university router. Outbound traffic
  from the VM is NAT-ed twice: first by VirtualBox (to the Mac's address), then by the router
  (to the public IP). We deliberately do not publish the public IP in the evidence.
* **Loopback** `127.0.0.0/8` never leaves the machine. That is why binding Gunicorn to
  `127.0.0.1` makes it unreachable from outside even without a firewall.

## 2. VirtualBox NAT and port forwarding

In NAT mode the VM sits behind a virtual router inside VirtualBox. Outbound connections work
(apt, pip, dig, curl); **inbound** connections only work through explicit port-forwarding rules
on the host:

| Rule | Host side (Mac) | Guest side (VM) | Used for |
|---|---|---|---|
| ssh | `127.0.0.1:2222` | `10.0.2.15:22` | VS Code Remote-SSH, terminal SSH |
| http | `127.0.0.1:8080` | `10.0.2.15:80` | browser → Nginx |

So on the Mac you use `ssh -p 2222 user@127.0.0.1` and `http://127.0.0.1:8080/`, while
**inside the guest** the services are on 22 and 80. Firewall rules are evaluated in the
guest and must therefore allow **22** and **80**, not 2222/8080. Connections arrive with source
address `10.0.2.2` (seen in `ss` and in `journalctl -u ssh`: `Accepted … from 10.0.2.2`).

Add the HTTP forward on the Mac (VM running):

```bash
VBoxManage controlvm "<vm-name>" natpf1 "http,tcp,127.0.0.1,8080,,80"
VBoxManage showvminfo "<vm-name>" | grep -i 'NIC 1 Rule'
curl -i http://127.0.0.1:8080/health
```

## 3. Ports and listeners

`sudo ss -tlnp` (t = TCP, l = listening, n = numeric, p = process) shows the expected state:

| Local address | Process | Reachable from outside? |
|---|---|---|
| `0.0.0.0:22`, `[::]:22` | sshd | yes, allowed by UFW |
| `0.0.0.0:80`, `[::]:80` | nginx | yes, allowed by UFW |
| `127.0.0.1:8000` | gunicorn | **no**, loopback only |
| `127.0.0.53:53` | systemd-resolved | no, loopback only |
| `127.0.0.1:631` | cupsd (desktop print service) | no, loopback only |

`0.0.0.0` means "all IPv4 interfaces"; `127.0.0.1` means "this machine only".
Well-known ports: 22 SSH, 53 DNS, 80 HTTP, 443 HTTPS; ports ≥ 1024 (like 8000) can be bound
by unprivileged users, which is why Gunicorn does not need root.

## 4. Firewall (UFW)

UFW is a front end to netfilter (nftables backend on 24.04). Policy:

```
Default: deny (incoming), allow (outgoing), deny (routed)
22/tcp   ALLOW IN  Anywhere   # SSH
80/tcp   ALLOW IN  Anywhere   # HTTP (nginx)
443/tcp  ALLOW IN  Anywhere   # HTTPS (nginx)
```

* Rules are added **before** `ufw enable`, so the active SSH session is never cut off;
  `ufw reset` is never used.
* UFW tracks connection state, so replies to outbound connections are allowed automatically.
* Loopback traffic is always allowed, so blocking port 80 is only visible from **outside** the
  VM (see the optional firewall exercise in troubleshooting).

## 5. DNS

`dig example.com` asks the local stub resolver (`127.0.0.53`, systemd-resolved), which forwards
to the upstream resolver supplied by VirtualBox DHCP. The answer section contains the
**A record** (IPv4 address) with its **TTL** (seconds it may be cached). Useful variants:

```bash
dig example.com A +noall +answer   # just the answer
dig +short github.com              # address only
dig @1.1.1.1 example.com           # bypass the local resolver: isolates resolver problems
dig -x 1.1.1.1 +short              # reverse lookup (PTR)
resolvectl status                  # which DNS servers the system uses
```

Resolution chain for a name: stub resolver → recursive resolver → root servers (`.`) → TLD
servers (`.com`) → authoritative servers for the domain → answer cached for TTL seconds.

This project has **no domain name**. The VM is reached by IP/port forward, so DNS is
only used for outbound lookups (apt, pip, GitHub). In production you would create an `A`
record `app.example.com → <public IP>`.

## 6. ICMP and ping

`ping` sends ICMP Echo Request (type 8) and waits for Echo Reply (type 0). It tests
layer-3 reachability and round-trip time, **not** whether a TCP service works.

Limitations, all relevant here:

* Many hosts and firewalls drop ICMP, so "no ping reply" does not prove the host is down.
* VirtualBox NAT does not forward ICMP like a real router; it emulates ping using the host's
  own sockets. Results to the Internet may therefore differ from a real network, and
  you cannot ping the VM from the Mac through a port forward (forwards are TCP/UDP only).
* A host can answer ping while Nginx is down, and vice versa. Use `curl` for HTTP and
  `ss`/`nc` for ports.

## 7. How an HTTP request reaches the app (layer by layer)

Example: `curl http://127.0.0.1:8080/health` on the Mac.

| Step | Layer (TCP/IP · OSI) | What happens |
|---|---|---|
| 1 | Application (7) | curl builds `GET /health HTTP/1.1`, `Host: 127.0.0.1:8080`. With a domain name it would first ask **DNS** for the A record; here the IP is given, so no lookup. |
| 2 | Transport (4) | the Mac's kernel opens a **TCP** connection (SYN, SYN-ACK, ACK) from an ephemeral port to `127.0.0.1:8080`. |
| 3 | NAT (3/4) | VirtualBox owns host port 8080 and creates a new TCP connection to guest `10.0.2.15:80`; source becomes `10.0.2.2`. |
| 4 | Network (3) | IP packets `10.0.2.2 → 10.0.2.15` are delivered on the virtual NIC. |
| 5 | Link (2) / Physical (1) | Ethernet frames on the emulated adapter; MAC addresses resolved via ARP. |
| 6 | Firewall | netfilter INPUT: state NEW, `dport 80/tcp` → ALLOW. |
| 7 | Transport | the kernel hands the connection to the socket Nginx listens on (`0.0.0.0:80`). |
| 8 | Application | Nginx parses the request, matches `location = /health`, opens/reuses an HTTP/1.1 connection to `127.0.0.1:8000`, adds `X-Forwarded-For: 10.0.2.2`, `X-Real-IP`, `X-Forwarded-Proto: http`. |
| 9 | Application | Gunicorn worker receives it, calls Flask via WSGI; ProxyFix sets `remote_addr` from the header; Flask returns `200` + JSON. |
| 10 | Back | response flows Gunicorn → Nginx (adds headers, logs to `devops-webapp.access.log`) → VirtualBox → curl. TCP connections are then kept alive or closed (FIN). |

`curl -v http://127.0.0.1/health` on the guest shows steps 2, 8 and 10 directly
(`* Connected to 127.0.0.1 port 80`, `> GET /health`, `< HTTP/1.1 200 OK`).

## 8. HTTP vs HTTPS <a id="https"></a>

* **HTTP** sends everything in plain text over TCP port 80.
* **HTTPS** = HTTP inside **TLS** (normally TCP 443). TLS gives encryption, integrity and
  server authentication with an X.509 certificate signed by a trusted CA.

**Status in this project (honest):** UFW allows `443/tcp`, but Nginx has no TLS server
block and no certificate, so `curl https://127.0.0.1/` fails with "connection refused".
Getting a trusted certificate from Let's Encrypt requires (1) a domain name with a public DNS
record and (2) the server being reachable on port 80/443 from the Internet for the ACME
challenge. A NAT-ed VirtualBox VM has neither. On a cloud VM with a domain the steps would be:

```bash
sudo apt install certbot python3-certbot-nginx
sudo certbot --nginx -d app.example.com      # obtains cert, adds listen 443 ssl, redirect
sudo certbot renew --dry-run
```

A self-signed certificate was intentionally **not** created: browsers would reject it and it
could be mistaken for working HTTPS.
