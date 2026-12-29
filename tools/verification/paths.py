"""Select external storage and the pinned tools. No writes or temp files here."""
from pathlib import Path
import os
import shlex
import sys


def external(name, value, root):
    path = Path(value)
    if not path.is_absolute():
        raise ValueError(f"{name} must be absolute")
    resolved = path.resolve()
    # Check lexical containment too. Following a link out of a legacy state
    # directory must not turn it into a supported location.
    if resolved.is_relative_to(root) or Path(os.path.normpath(path)).is_relative_to(root):
        raise ValueError(f"{name} must be outside the checkout")
    return resolved


def settings(root, env, evidence):
    home = Path(env["HOME"])
    tmp = external("TMPDIR", env.get("TMPDIR") or "/tmp", root)
    if not tmp.is_dir() or not os.access(tmp, os.W_OK | os.X_OK):
        raise ValueError("TMPDIR must be an existing writable directory")
    tools = external("ZEROSHOT_TOOLS", env.get("ZEROSHOT_TOOLS") or home / ".local", root)
    if env.get("HEKATE_CACHE"):
        cache = external("HEKATE_CACHE", env["HEKATE_CACHE"], root)
    else:
        xdg = external("XDG_CACHE_HOME", env.get("XDG_CACHE_HOME") or home / ".cache", root)
        cache = external("cache", xdg / "hekate", root)
    binary = external("tool directory", tools / "bin", root)
    # Keep the public path in PATH. Bootstrap may publish a new target after
    # these settings were calculated. Validate both the link and its referent.
    paths = []
    for path in ("hekate-pins/ghc/bin", "hekate-pins/cabal", "hekate-pins/stack",
                 "hekate-pins/node/bin", "hekate-ghc/bin", "hekate-cabal", "hekate-stack",
                 "hekate-node/bin"):
        external("tool", binary / path, root)
        paths.append(binary / path)
    for path in ("hekate-ghc", "hekate-ghcup", "hekate-node"):
        external("tool", binary / path, root)
    for path in ("cabal/config", "cabal/packages", "cabal/store", ".ghcup",
                 "node.tar.xz", "npm", "quint", "quint/node_modules", "quint/package.json",
                 "quint/package-lock.json"):
        external("cache", cache / path, root)
    return dict(TMPDIR=tmp, HEKATE_CACHE=cache, ZEROSHOT_TOOLS=tools,
                STACK_ROOT=external("Stack", cache / "stack", root),
                CABAL_DIR=external("Cabal", cache / "cabal", root),
                QUINT=external("Quint", cache / "quint/node_modules/.bin/quint", root),
                PATH=os.pathsep.join(map(str, [*paths, binary, env["PATH"]])),
                out=external("evidence", Path.cwd() / evidence, root) if evidence else "")


if __name__ == "__main__":
    try:
        values = settings(Path(__file__).resolve().parents[2], os.environ, sys.argv[1])
    except (ValueError, RuntimeError, OSError) as exc:
        sys.exit(str(exc))
    for key, value in values.items():
        print(f"export {key}={shlex.quote(str(value))}")
