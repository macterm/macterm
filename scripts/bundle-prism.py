#!/usr/bin/env python3
"""Make Macterm/Markdown/prism.js: Prism and its languages in one file.

Run it after you change VERSION, INTEGRITY or LANGUAGES, and commit the result.
The build does not run it. It downloads the npm package and stops when the
package does not have the hash below.

    python3 scripts/bundle-prism.py
"""

import base64
import hashlib
import io
import json
import pathlib
import tarfile
import urllib.request

VERSION = "1.30.0"
INTEGRITY = "DEvV2ZF2r2/63V+tK8hQvrR2ZGn10srHbXviTlcv7Kpzw8jWiNTqbVgjO3IY8RxrrOUF8VPMQQFysYYYv0YZxw=="
LANGUAGES = """
    markup css clike javascript
    applescript awk bash batch c clojure cmake cpp csharp csv dart diff docker
    editorconfig elixir elm erlang fsharp git glsl go go-module graphql groovy
    haskell hcl http ignore ini java jq json json5 jsx julia kotlin latex
    less lisp llvm log lua makefile markdown nginx nim nix objectivec ocaml
    odin pascal perl php powershell properties protobuf python r regex ruby
    rust sass scala scheme scss shell-session solidity sql swift systemd tcl
    toml tsx typescript verilog vhdl vim wasm wgsl yaml zig
""".split()

OUTPUT = pathlib.Path(__file__).parent.parent / "Macterm/Markdown/prism.js"


def as_list(value):
    return [value] if isinstance(value, str) else list(value or [])


def main():
    url = f"https://registry.npmjs.org/prismjs/-/prismjs-{VERSION}.tgz"
    with urllib.request.urlopen(url) as response:
        data = response.read()
    if base64.b64encode(hashlib.sha512(data).digest()).decode() != INTEGRITY:
        raise SystemExit(f"error: {url} does not have the expected hash")
    package = tarfile.open(fileobj=io.BytesIO(data))

    def read(path):
        return package.extractfile(f"package/{path}").read().decode().strip()

    known = json.loads(read("components.json"))["languages"]
    order = []

    def add(name):
        if name in order:
            return
        # An optional language must come first only when the bundle has it.
        optional = [other for other in as_list(known[name].get("optional")) if other in LANGUAGES]
        for other in as_list(known[name].get("require")) + as_list(known[name].get("modify")) + optional:
            add(other)
        order.append(name)

    for name in LANGUAGES:
        add(name)
    parts = [f"/* Prism {VERSION} (MIT, https://prismjs.com). Made by scripts/bundle-prism.py. Do not edit. */"]
    parts.append(read("components/prism-core.min.js"))
    parts += [read(f"components/prism-{name}.min.js") for name in order]
    OUTPUT.write_text(";\n".join(parts).replace("*/;", "*/") + "\n")
    print(f"{OUTPUT.name}: {len(order)} languages, {OUTPUT.stat().st_size} bytes")


if __name__ == "__main__":
    main()
