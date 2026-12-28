# Verify cached and new tool archives before unpacking.
download() {
  local url=$1 file=$2 digest=$3
  if [[ ! -f $file ]]; then
    curl -fLsS --retry 3 --max-time 300 "$url" -o "$file.part"
    echo "$digest  $file.part" | sha256sum -c -
    mv "$file.part" "$file"
  fi
  echo "$digest  $file" | sha256sum -c -
}
