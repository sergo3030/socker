# Shared helper for the tests that need an image (tasks 2 and 3 onwards).
#
# make_tiny_image SOCKER_HOME builds an image called "tiny": a folder with
# nothing in it but busybox, one static program that can pretend to be sh, ls,
# cat, ps and about 270 other tools. Install it with:  sudo apt install busybox-static
#
# The layout it creates is the layout socker uses:
#   $SOCKER_HOME/images/NAME/rootfs/   <- the root filesystem of the image

make_tiny_image() {
  local socker_home="$1" root bb applet
  bb="$(command -v busybox)" || {
    echo "busybox not found. Install it with: sudo apt install busybox-static" >&3
    return 1
  }
  root="$socker_home/images/tiny/rootfs"
  mkdir -p "$root"/{bin,dev,etc,home,mnt,proc,root,sys,tmp}
  cp "$bb" "$root/bin/busybox"
  for applet in $("$root/bin/busybox" --list); do
    [ "$applet" = busybox ] || ln -s busybox "$root/bin/$applet"
  done
  echo "tiny-busybox" >"$root/etc/socker-image"
}

# wait_for_path PATH [TENTHS]: wait until PATH exists (a glob is allowed), checking
# every 0.1 seconds, 100 times by default. Fails if it never appears. Used to know
# that a container running in the background has started.
wait_for_path() {
  local i
  for ((i = 0; i < ${2:-100}; i++)); do
    compgen -G "$1" >/dev/null && return 0
    sleep 0.1
  done
  echo "timed out waiting for $1" >&3
  return 1
}
