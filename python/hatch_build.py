"""Builds the library the binding loads, and puts it in the wheel.

The wheel holds no extension module, so it serves every version of Python, but it is specific
to a platform because of the library. Run as a script to build the library into the source
tree, which is where an editable install loads it from::

    python hatch_build.py
"""

from __future__ import annotations

import re
import shutil
import subprocess
from pathlib import Path
from typing import Any

try:
    from hatchling.builders.hooks.plugin.interface import BuildHookInterface
    from packaging.tags import platform_tags
except ImportError:  # Run as a script, without the build backend.
    BuildHookInterface = object  # type: ignore[assignment,misc]

ROOT = Path(__file__).resolve().parent


def build_library() -> None:
    """Builds the library into the package, with the script every binding builds it with."""
    script = ROOT.parent / "Scripts" / "build-c-library.sh"
    built = subprocess.run([script], check=True, stdout=subprocess.PIPE, text=True)
    library = ROOT / "src" / "swiftmmkv" / "_lib"
    library.mkdir(exist_ok=True)
    shutil.copy(built.stdout.strip(), library)


def platform_tag() -> str:
    """The platform a wheel that holds the library built here runs on."""
    # On Linux the tag of the machine itself comes first, and then the one that names its C
    # library, which is the one a package index accepts.
    tag = next(tag for tag in platform_tags() if not tag.startswith("linux_"))
    # The library runs on the oldest macOS the Swift package supports, whatever built it.
    return re.sub(r"^macosx_\d+_\d+", "macosx_13_0", tag)


class SwiftLibraryBuildHook(BuildHookInterface):  # type: ignore[type-arg]
    PLUGIN_NAME = "custom"

    def initialize(self, version: str, build_data: dict[str, Any]) -> None:
        build_library()
        build_data["pure_python"] = False
        build_data["tag"] = f"py3-none-{platform_tag()}"


if __name__ == "__main__":
    build_library()
