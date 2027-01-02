# One image for the three machines of the test; the standby server is a Debian, as a small computer would be.
FROM debian:13
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
  ansible-core bridge-utils ca-certificates curl dnsmasq-base ipxe ipxe-qemu iproute2 nginx openssh-client openssh-server \
  python3-apt python3-pytest qemu-system-x86 seabios systemd systemd-sysv \
  && rm -f /etc/nginx/sites-enabled/default && systemctl mask nginx ssh && useradd -m -s /bin/bash reader
CMD ["/lib/systemd/systemd"]
