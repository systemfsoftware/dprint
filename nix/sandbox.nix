{ pkgs, delegationGate }:
let
  syntheticHome = "/home/sandbox";
  bwrap = "${pkgs.bubblewrap}/bin/bwrap";
  bashBin = "${pkgs.bash}/bin";
  coreutilsBin = "${pkgs.coreutils}/bin";
  cacertFile = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
  glibcLib = "${pkgs.glibc}/lib";
  gitBin = "${pkgs.git}/bin/git";
in
{
  inherit syntheticHome;

  mkSandbox =
    { name, binary }:
    let
      gate = "${delegationGate { inherit name; }}/bin/${name}-delegation-gate";
    in
    pkgs.writeShellScriptBin name ''
      set -eu

      synthetic_home=${syntheticHome}

      host_home=''${HOME-}
      host_home_real=
      if [ -n "$host_home" ] && [ -d "$host_home" ]; then
        host_home_real=$(cd "$host_home" && pwd -P)
      fi

      # A path reaches the sandbox only when it is a plain absolute path made of
      # [A-Za-z0-9_/.-] and is neither the root nor the home directory. The
      # character restriction keeps the mounted path free of anything a shell,
      # a glob or a path parser would treat specially, and refusing the home
      # directory keeps a writable bind from exposing every dotfile a user owns.
      safe_path() {
        case "$1" in
          ""|"/") return 1 ;;
        esac
        if [ -n "$host_home" ]; then
          case "$1" in
            "$host_home"|"''${host_home%/}") return 1 ;;
          esac
        fi
        if [ -n "$host_home_real" ]; then
          case "$1" in
            "$host_home_real"|"''${host_home_real%/}") return 1 ;;
          esac
        fi
        case "$1" in
          *[!A-Za-z0-9_/.-]*) return 1 ;;
        esac
        return 0
      }

      # A refused path is an error, never a silent drop of the bind: dropping the
      # project or cache bind would run dprint against an incomplete view of the
      # repository or silently re-download every plugin.
      refuse() {
        echo "dprint sandbox: refusing to run: $2 '$1' is empty, the root, the home directory, or outside [A-Za-z0-9_/.-]" >&2
        exit 1
      }

      # Project root: the git toplevel when the working directory is inside a
      # work tree, otherwise the working directory itself.
      pwd_real=$(pwd -P)
      project=
      toplevel=$(${gitBin} -C "$pwd_real" rev-parse --show-toplevel 2>/dev/null || true)
      if [ -n "$toplevel" ] && [ -d "$toplevel" ]; then
        project=$(cd "$toplevel" && pwd -P || true)
      fi
      if [ -z "$project" ]; then
        project=$pwd_real
      fi
      safe_path "$project" || refuse "$project" "the project root"
      safe_path "$pwd_real" || refuse "$pwd_real" "the working directory"

      # dprint's cache directory (downloaded and compiled plugins live here). It
      # is created on the host when absent so the first sandboxed run has
      # somewhere to write.
      if [ -n "''${DPRINT_CACHE_DIR-}" ]; then
        cache_src=$DPRINT_CACHE_DIR
      else
        cache_base=''${XDG_CACHE_HOME-}
        if [ -z "$cache_base" ] && [ -n "$host_home" ]; then
          cache_base=$host_home/.cache
        fi
        if [ -z "$cache_base" ]; then
          refuse "(unset)" "the dprint cache directory (set DPRINT_CACHE_DIR or HOME)"
        fi
        cache_src=$cache_base/dprint
      fi
      ${coreutilsBin}/mkdir -p "$cache_src" 2>/dev/null \
        || refuse "$cache_src" "the dprint cache directory (cannot create)"
      cache=$(cd "$cache_src" && pwd -P || true)
      if [ -z "$cache" ]; then
        refuse "$cache_src" "the dprint cache directory"
      fi
      safe_path "$cache" || refuse "$cache" "the dprint cache directory"

      # PATH inside the sandbox contains only /nix/store entries taken from the
      # caller's PATH (so an exec-plugin command provided by Nix still
      # resolves), followed by a base of bash and coreutils. Nothing from /usr,
      # /bin or a home directory leaks in.
      store_paths=
      set -f
      _old_ifs=$IFS
      IFS=:
      for entry in ''${PATH-}; do
        [ -n "$entry" ] || continue
        [ -d "$entry" ] || continue
        real=$(cd "$entry" 2>/dev/null && pwd -P) || continue
        case "$real" in
          /nix/store/*) store_paths=''${store_paths:+$store_paths:}$real ;;
        esac
      done
      IFS=$_old_ifs
      set +f
      inner_path=''${store_paths:+$store_paths:}${bashBin}:${coreutilsBin}

      # Network is on by default so a cold cache can resolve any URL or npm:
      # plugin the user's own dprint.json names. DPRINT_OFFLINE=1 is the
      # opposite policy: no network, and the cache goes read-only so a miss
      # fails instead of quietly reaching out.
      offline=0
      if [ "''${DPRINT_OFFLINE-}" = 1 ]; then
        offline=1
      fi
      net_args=()
      cache_bind=--bind
      if [ "$offline" = 1 ]; then
        net_args=(--unshare-net)
        cache_bind=--ro-bind
      fi

      forward_vars=(TERM LANG LC_ALL NO_COLOR FORCE_COLOR HTTP_PROXY HTTPS_PROXY NO_PROXY http_proxy https_proxy no_proxy)

      gate_rc=0
      ${gate} || gate_rc=$?
      case "$gate_rc" in
        0)
          if [ "$offline" = 1 ]; then
            echo "dprint sandbox: refusing to run: DPRINT_OFFLINE=1 cannot isolate the network without user namespaces" >&2
            exit 126
          fi
          if [ "''${SANDBOX_WRAPPER_DEBUG-}" = 1 ]; then
            echo "dprint sandbox: standing down to the outer sandbox with a scrubbed environment" >&2
          fi
          standdown_home="$cache/.sandbox-home"
          ${coreutilsBin}/mkdir -p "$standdown_home" || {
            echo "dprint sandbox: refusing to run: '$standdown_home' cannot be created inside the cache directory" >&2
            exit 1
          }
          standdown_home_real=$(cd "$standdown_home" && pwd -P) || {
            echo "dprint sandbox: refusing to run: '$standdown_home' cannot be resolved inside the cache directory" >&2
            exit 1
          }
          cache_real=$(cd "$cache" && pwd -P) || {
            echo "dprint sandbox: refusing to run: '$cache' cannot be resolved as the cache directory" >&2
            exit 1
          }
          if [ "$standdown_home_real" != "$cache_real/.sandbox-home" ] || [ -L "$standdown_home" ] || [ ! -d "$standdown_home" ]; then
            echo "dprint sandbox: refusing to run: '$standdown_home' is not a plain directory inside the cache directory" >&2
            exit 1
          fi
          scrub_args=(
            "HOME=$standdown_home_real"
            "PATH=$inner_path"
            "DPRINT_CACHE_DIR=$cache"
            "SSL_CERT_FILE=${cacertFile}"
          )
          for var in "''${forward_vars[@]}"; do
            value=$(${coreutilsBin}/printenv "$var" 2>/dev/null || true)
            if [ -n "$value" ]; then
              scrub_args+=("$var=$value")
            fi
          done
          exec ${coreutilsBin}/env -i "''${scrub_args[@]}" ${binary} "$@"
          ;;
        1) ;;
        *) exit "$gate_rc" ;;
      esac

      etc_args=()
      for f in /etc/resolv.conf /etc/hosts /etc/nsswitch.conf; do
        if [ -e "$f" ]; then
          target=$(${coreutilsBin}/readlink -f "$f" 2>/dev/null || true)
          if [ -z "$target" ] || [ ! -e "$target" ]; then
            target=$f
          fi
          etc_args+=(--ro-bind "$target" "$f")
        fi
      done

      env_args=(
        --setenv HOME "$synthetic_home"
        --setenv PATH "$inner_path"
        --setenv DPRINT_CACHE_DIR "$cache"
        --setenv SSL_CERT_FILE ${cacertFile}
      )
      for var in "''${forward_vars[@]}"; do
        value=$(${coreutilsBin}/printenv "$var" 2>/dev/null || true)
        if [ -n "$value" ]; then
          env_args+=(--setenv "$var" "$value")
        fi
      done

      rc=0
      ${bwrap} \
        --ro-bind /nix/store /nix/store \
        --ro-bind ${glibcLib} /lib \
        --ro-bind ${glibcLib} /lib64 \
        --dev /dev \
        --tmpfs /tmp \
        --tmpfs "$synthetic_home" \
        "''${etc_args[@]}" \
        --bind "$project" "$project" \
        "$cache_bind" "$cache" "$cache" \
        --chdir "$pwd_real" \
        --unshare-pid --unshare-ipc --unshare-uts \
        "''${net_args[@]}" \
        --new-session --die-with-parent \
        --clearenv \
        "''${env_args[@]}" \
        -- ${binary} "$@" || rc=$?
      # Ubuntu 23.10+ refuses user namespaces to any bwrap its AppArmor profiles do not name, and a Nix store bwrap is
      # never named. Checked only after a failure, so a run that works pays nothing.
      if [ "$rc" -ne 0 ] && [ "$(${coreutilsBin}/cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null)" = 1 ]; then
        echo "dprint sandbox: if the error above begins with 'bwrap:', AppArmor (kernel.apparmor_restrict_unprivileged_userns=1) blocked the sandbox. Grant 'userns' to /nix/store/*-bubblewrap-*/bin/bwrap with an AppArmor profile, or run: sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0" >&2
      fi
      # A sandbox that cannot start fails before dprint runs; a one-line probe, run only after a failure, tells that
      # apart from a formatting failure, and an outer sandbox that forbids nested user namespaces is the usual cause.
      if [ "$rc" -ne 0 ] && ! ${bwrap} --ro-bind /nix/store /nix/store --dev /dev -- ${coreutilsBin}/true 2>/dev/null; then
        echo "dprint sandbox: bubblewrap cannot start here. If this already runs inside another sandbox that forbids nested user namespaces, set SANDBOX_DELEGATED=1 to let that sandbox confine dprint instead." >&2
      fi
      exit "$rc"
    '';
}
