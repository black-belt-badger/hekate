"""Pin public module membership and compare installed definitions with the import."""
from collections import defaultdict
import difflib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys

tag, work, store, out = (Path(arg).resolve() for arg in sys.argv[1:])
version = subprocess.check_output(["ghc", "--numeric-version"], text=True).strip()
settings = ["--interactive", "-ignore-dot-ghci", "-v0", "-i", "-hide-all-packages",
            "-dppr-cols=1000000", "-fprint-explicit-foralls", "-fprint-explicit-kinds"]
reference = "mcp-fourteen"
protocol = "Hekate.Shared.Protocol"
exposed = {reference: ["MCP", "MCP.Host", "MCP.Shape"],
           "hekate-shared": ["Hekate.Shape", "Hekate.Shared", protocol],
           "hekate-client": ["Hekate.Client"], "hekate-server": ["Hekate.Server"]}
(out / "api-settings.txt").write_text(version + "\n" + " ".join(settings) + "\n")


def database(label):
    build = work / label
    if label != "import":
        build /= "dist-newstyle"
    return build / "packagedb" / f"ghc-{version}"


def project_packages(label):
    if label == "import":
        return [reference]
    return list(json.loads((out / f"{label}-roots.json").read_text()))


def flags(label):
    packages = project_packages(label)
    return ["-package-db", store, "-package-db", database(label),
            *[arg for name in packages for arg in ("-package", name)]]


def diff(name, expected, actual):
    delta = "".join(difflib.unified_diff(sorted(line + "\n" for line in expected),
                                         sorted(line + "\n" for line in actual), "mapped", "installed"))
    (out / (name + ".diff")).write_text(delta)
    if delta:
        sys.exit(f"Installed interface changed, see {name}.diff")


def public_map():
    old, new = defaultdict(list), defaultdict(list)
    for line in Path("packaging/api-map.tsv").read_text().splitlines():
        origin, export, destination = line.split("\t")
        old[origin.replace("Hekate", "MCP")].append(export)
        # Settings was abstract on the caller and open on Host. The latter
        # covers both in the combined client surface.
        if (origin, export) != ("Hekate", "Settings"):
            new[destination].append(export)
    new["Hekate.Client"].append("httpSessionConnection")
    new[protocol] = [row.split("\t")[0] for row in Path("packaging/protocol.tsv").read_text().splitlines()]
    return old, new


def public_names(raw):
    return [re.sub(r"(?:[A-Z]\w*\.)+", "", name.strip()) for name in raw.splitlines()]


def inspect(label, expected):
    folder = work / (label + "-inspection")
    folder.mkdir()

    def ghci(commands, extra=()):
        result = subprocess.run(["ghc", *settings, *extra, *flags(label)], input=commands, text=True,
                                cwd=folder, capture_output=True, check=True)
        if result.stderr or not result.stdout:
            raise RuntimeError((commands, result.stderr))
        return result.stdout

    report = []
    browsed = []
    names = {}
    modules = []
    for package in project_packages(label):
        def field(name):
            return subprocess.check_output(["ghc-pkg", f"--package-db={database(label)}", "field",
                                            package, name, "--simple-output"], text=True).strip()

        assert sorted(field("exposed-modules").split()) == sorted(exposed[package]), package
        assert field("version") == ("0.0.14.14" if label == "import" else "0.1.0.0")
        report.append(package + "-" + field("version") + "\n")
        for module in exposed[package]:
            path = Path(field("import-dirs")) / (module.replace(".", "/") + ".hi")
            iface = subprocess.check_output(["ghc", "--show-iface", path], text=True)
            (out / (module + ".iface")).write_text(iface)
            raw = iface.split("\nexports:\n")[1].split("\ndirect module dependencies:")[0]
            diff(module, expected[module], public_names(raw))
            browse = ghci(f":browse {module}\n")
            report.append(f"[{module}]\n{raw}\n{browse}")
            if module == protocol:
                check_protocol(ghci)
                continue
            modules.append(module)
            browsed.extend(browse.splitlines())
            for typ in re.findall(r"^type (\S+) :: ", browse, re.M):
                name = typ.split(".")[-1]
                names[name] = module + "." + name
    # Inspect the union, with the same scope on both sides. Inspect duplicate
    # types such as Settings only once. :browse alone cannot prove visibility.
    info = ghci(":module + " + " ".join(modules) + "\n:info! " +
                " ".join(names[k] for k in sorted(names)) + "\n")
    assert "instance " in info
    (out / f"{label}.api").write_text("".join(report) + info)
    return set(browsed), info.splitlines()


def check_protocol(ghci):
    signature = ghci(f":browse {protocol}\n", ["-dsuppress-module-prefixes"])
    (out / "protocol.api").write_text(signature)
    expected = Path("packaging/protocol.types").read_text().splitlines()
    diff("protocol-types", expected, signature.splitlines())


moves = {"MCP": "Hekate.Client", "MCP.Host": "Hekate.Server", "MCP.Client": "Hekate.Client.Engine",
         "MCP.Server": "Hekate.Server.Engine", "MCP.Attempt": "Hekate.Client.Attempt",
         "MCP.Runtime": "Hekate.Client.Runtime", "MCP.Stdio": "Hekate.Client.Stdio",
         **{"MCP." + m: "Hekate." + m for m in ("Contract", "Definition", "Wire", "Shape")}}


def normalize(line):
    line = re.sub(r"\b(?:mcp-fourteen-0\.0\.14\.14|hekate-(?:client|server|shared)-0\.1\.0\.0):", "", line)
    line = line.replace("MCP.Attempt.deadlineAfter", "Hekate.Clock.deadlineAfter")
    for old in sorted(moves, key=len, reverse=True):
        line = re.sub(r"\b" + re.escape(old) + r"\b", moves[old], line)
    # Generic metadata embeds the defining package as a type-level string.
    return re.sub(r'"(?:mcp-fourteen-0\.0\.14\.14|hekate-(?:client|server|shared)-0\.1\.0\.0)(?:-inplace)?"',
                  '"local"', line)


def migrated(path):
    text = (tag / path).read_text()
    publisher = path.startswith("examples/Seller")
    imports = ["import Hekate.Shared"]
    if not publisher:
        imports.append("import Hekate.Client hiding (Settings(..))")
    text = text.replace("import MCP\n", "\n".join(imports) + "\n")
    text = text.replace("import MCP.Shape", "import Hekate.Shape")
    if path == "examples/Buyer.hs":
        text = text.replace("import qualified MCP.Host as H\n", "").replace("H.stdio", "stdio")
    else:
        text = text.replace("import qualified MCP.Host as H", "import qualified Hekate.Server as H")
    if path == "checks/CleanupBoundary.hs":
        text = text.replace("import qualified Hekate.Server as H",
                            "import qualified Hekate.Server as H\nimport qualified Hekate.Client as C")
        text = re.sub(r"\bH\.(Frame|Response)\b", r"\1", text)
        text = re.sub(r"\bH\.(Incoming|Interactive|ControlPost|closeGraceUs|httpConnection)\b", r"C.\1", text)
    return text


def compile_probe(label, folder, main, *, rejection=None):
    cmd = ["ghc", "-XGHC2021", "-threaded", "-Wall", "-Werror", "-i", "-i.",
           "-hide-all-packages", *flags(label), "-package", "base", "-package", "text",
           "-package", "aeson", "-package", "bytestring", "-package", "deepseq", main + ".hs"]
    if rejection:
        cmd.append("-fno-code")
    else:
        cmd.extend(["-o", "probe"])
    log = out / (folder.name + ".log")
    with log.open("w") as stream:
        result = subprocess.run(cmd, cwd=folder, stdout=stream, stderr=subprocess.STDOUT)
    if rejection:
        message = log.read_text()
        assert result.returncode == 1 and re.search(rejection, message, re.I), log
    else:
        assert result.returncode == 0, log
        if main == "Check":
            subprocess.run(["./probe"], cwd=folder, timeout=15, check=True)


def external_probes():
    for main, label, files in [("Seller", "server", ["examples/SellerPolicy.hs", "examples/Seller.hs"]),
                               ("Buyer", "client", ["examples/Checkout.hs", "examples/Buyer.hs"]),
                               ("CleanupBoundary", "joint", ["checks/CleanupBoundary.hs"])]:
        for project in ("import", label):
            folder = work / f"tag-{project}-{main}"
            folder.mkdir()
            for path in files:
                target = folder / Path(path).name
                target.write_text((tag / path).read_text() if project == "import" else migrated(path))
            compile_probe(project, folder, main)
    for label in ("client", "server"):
        folder = work / ("purchase-" + label)
        folder.mkdir()
        for source in (work / label / ("hekate-" + label) / "examples").glob("*.hs"):
            shutil.copyfile(source, folder / source.name)
        compile_probe(label, folder, "Seller" if label == "server" else "Buyer")
    relay = work / "purchase"
    relay.mkdir()
    for name, label in [("buyer", "client"), ("seller", "server")]:
        shutil.copy(work / ("purchase-" + label) / "probe", relay / name)
    with (out / "purchase.log").open("w") as stream:
        subprocess.run([sys.executable, "-u", Path("packaging/consumer/conversations.py").resolve()],
                       cwd=relay, stdout=stream, timeout=45, check=True)
    for label in ("shared", "joint"):
        folder = work / ("typed-" + label)
        folder.mkdir()
        shutil.copyfile(f"packaging/{label}.hs", folder / "Check.hs")
        compile_probe(label, folder, "Check")
    for label, forbidden in [("shared", ["Hekate.Client", "Hekate.Server"]),
                             ("client", ["Hekate.Server"]), ("server", ["Hekate.Client"]),
                             ("joint", ["Hekate", "Hekate.Host"])]:
        for module in forbidden:
            folder = work / f"absent-{label}-{module}"
            folder.mkdir()
            (folder / "Absent.hs").write_text(f"module Absent where\nimport {module}\n")
            compile_probe(label, folder, "Absent", rejection=r"Could not find module.*" + re.escape(module))
    # Export lists and printed signatures alone do not distinguish match-only
    # pattern synonyms from definitions with an unchecked builder.
    for name in ("Product", "Display", "VendorKey"):
        folder = work / ("abstract-" + name)
        folder.mkdir()
        (folder / "Invalid.hs").write_text(
            "module Invalid where\nimport Hekate.Shared\nimport Hekate.Shared.Protocol\n"
            f"build = {name}\n")
        diagnostic = (r"Illegal term-level use of the type constructor .*VendorKey" if name == "VendorKey"
                      else r"non-bidirectional pattern synonym.*" + name)
        compile_probe("shared", folder, "Invalid", rejection=diagnostic)
    print("PASS isolated tag migrations, role exclusions, typed exchange and independent purchase")


old, new = public_map()
before, instances = inspect("import", old)
after, observed = inspect("joint", new)
# The session-aware disposer is the one additive client API. Its full type
# is also exercised by the installed consumer and the Triage application.
session_api, = [line for line in after if ".httpSessionConnection :: " in line]
diff("api", {normalize(x) for x in before}, {normalize(x) for x in after - {session_api}})
diff("instances", list(map(normalize, instances)), list(map(normalize, observed)))
print("PASS mapped exports, constructors, signatures, roles and instances")
external_probes()
