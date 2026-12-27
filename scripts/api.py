"""Compare the installed interface, including abstract constructor visibility."""
import difflib
from pathlib import Path
import re
import subprocess
import sys

tag, work, store, out = map(Path, sys.argv[1:])
version = subprocess.check_output(["ghc", "--numeric-version"], text=True).strip()
settings = ["--interactive", "-ignore-dot-ghci", "-v0", "-i", "-hide-all-packages",
            "-dppr-cols=1000000", "-fprint-explicit-foralls", "-fprint-explicit-kinds"]
(out / "api-settings.txt").write_text(version + "\n" + " ".join(settings) + "\n")


def installed(label, package, namespace):
    db = work / label / "packagedb" / f"ghc-{version}"
    consumer = work / f"{label}-consumer"
    consumer.mkdir()
    flags = ["-package-db", store, "-package-db", db, "-package", package]

    def field(name):
        return subprocess.check_output(["ghc-pkg", f"--package-db={db}", "field", package,
                                        name, "--simple-output"], text=True).strip()

    def ghci(commands):
        result = subprocess.run(["ghc", *settings, *flags], input=commands, text=True,
                                cwd=consumer, capture_output=True, check=True)
        if result.stderr or not result.stdout:
            raise RuntimeError((commands, result.stderr))
        return result.stdout

    modules = [namespace + suffix for suffix in ["", ".Host", ".Shape"]]
    assert field("exposed-modules").split() == modules
    report = package + "-" + field("version") + "\n"
    for module in modules:
        path = Path(field("import-dirs")) / (module.replace(".", "/") + ".hi")
        iface = subprocess.check_output(["ghc", "--show-iface", path], text=True)
        exports = iface.split("\nexports:\n")[1].split("\ndirect module dependencies:")[0]
        # :browse alone can display constructors that aren't exported.
        browse = ghci(f":browse {module}\n")
        types = re.findall(r"^type (\S+) :: ", browse, re.M)
        assert types and exports.strip(), module
        names = " ".join(module + "." + t.split(".")[-1] for t in types)
        info = ghci(f":module + {module}\n:info! {names}\n")
        assert "instance " in info, module
        report += f"[{module}]\n{exports}\n{browse}{info}"
    (out / f"{label}.api").write_text(report)

    # Recompile the same three tag programs, isolated from either source tree.
    for main, files in [("Seller", ["examples/SellerPolicy.hs", "examples/Seller.hs"]),
                        ("Buyer", ["examples/Checkout.hs", "examples/Buyer.hs"]),
                        ("CleanupBoundary", ["checks/CleanupBoundary.hs"])]:
        folder = consumer / main
        folder.mkdir()
        for filename in files:
            text = (tag / filename).read_text()
            if namespace == "Hekate":
                text = re.sub(r"^(import (?:qualified )?)MCP\b", r"\1Hekate", text, flags=re.M)
            (folder / Path(filename).name).write_text(text)
        subprocess.run(["ghc", "-XGHC2021", "-threaded", "-Wall", "-Werror",
                        "-hide-all-packages", *flags, "-package", "base", "-package", "text",
                        "-package", "aeson", "-package", "bytestring", "-package", "deepseq",
                        main + ".hs", "-o", "probe"], cwd=folder, check=True)
    return report


before = installed("import", "mcp-fourteen", "MCP")
after = installed("candidate", "hekate", "Hekate")
# Replace only the old package/version and the root of its module paths.
rules = [(r"\bmcp-fourteen-0\.0\.14\.14\b", "hekate-0.1.0.0"), (r"\bMCP\b", "Hekate")]
(out / "normalization.txt").write_text("".join(f"{old} -> {new}\n" for old, new in rules))
for old, new in rules:
    before = re.sub(old, new, before)
delta = "".join(difflib.unified_diff(before.splitlines(True), after.splitlines(True),
                                     "normalized import-v14.14", "candidate"))
(out / "api.diff").write_text(delta)
if delta:
    sys.exit("installed interface differs, see api.diff")
print("PASS installed exports, signatures, constructors, instances and renamed tag clients")
