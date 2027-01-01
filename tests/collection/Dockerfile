# The operating system of the server, with systemd, and the Ansible that Ubuntu ships.
FROM ubuntu:26.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
  ansible-core git nftables python3-apt systemd systemd-sysv ca-certificates
CMD ["/lib/systemd/systemd"]
