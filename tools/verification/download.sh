# Publish complete, verified downloads. Preserve an existing file on failure.
download() (
  set -eu
  local url=$1 file=$2 digest=$3 part
  if [[ -f $file ]] && echo "$digest  $file" | sha256sum --status -c -; then return; fi
  part=$(mktemp -- "${file}.XXXXXXXX")
  trap 'rm -f -- "$part"' EXIT
  curl -fLsS --retry 3 --max-time 300 "$url" -o "$part"
  echo "$digest  $part" | sha256sum -c -
  mv -fT -- "$part" "$file"
)

# GHC embeds its installation prefix. Build at a permanent unique path and
# expose the directory only after installation succeeds. Keep prior versions
# usable by processes that already selected them.
install_tool() (
  set -eu
  local name=$1 pins="$ZEROSHOT_TOOLS/bin/hekate-pins" dest
  shift
  mkdir -p -- "$pins"
  dest=$(mktemp -d -- "$pins/.$name.XXXXXXXX")
  if "$@" "$dest"; then
    ln -s -- "$dest" "$dest.link"
    mv -fT -- "$dest.link" "$pins/$name"
  else
    rm -rf -- "$dest"
    exit 1
  fi
)
