# shellcheck shell=bash
# Source it; needs HOST_KEY and a function die.

# The key is the only way into the new system, so a key that cannot be used must be found before the disk is erased.
check_key() {
  local type blob rest
  [ -s "$HOST_KEY.pub" ] || die "no public key at $HOST_KEY.pub (HOST_KEY)"
  [ "$(grep -c . "$HOST_KEY.pub")" = 1 ] || die "$HOST_KEY.pub must hold exactly one key"
  read -r type blob rest < "$HOST_KEY.pub" || true
  ssh-keygen -l -f "$HOST_KEY.pub" >/dev/null 2>&1 || die "$HOST_KEY.pub is not an SSH public key"
  # Either the agent holds the key, or the private key has no passphrase and belongs to the public one.
  if grep -qF -- "$type $blob" <<<"$(ssh-add -L 2>/dev/null)"; then return; fi
  rest="$(ssh-keygen -y -P '' -f "$HOST_KEY" 2>/dev/null </dev/null)" \
    || die "cannot use $HOST_KEY without a question: missing, readable by others, or it has a passphrase (then: ssh-add $HOST_KEY)"
  [[ "$rest " == "$type $blob "* ]] || die "$HOST_KEY and $HOST_KEY.pub are not a pair"
}
