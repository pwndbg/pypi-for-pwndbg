import os
from setuptools import Distribution, find_packages, setup
from setuptools.command.bdist_wheel import bdist_wheel


class BinaryDistribution(Distribution):
    def has_ext_modules(self):
        return True


class GdbWheel(bdist_wheel):
    def get_tag(self):
        # Use the target ABI in both the filename and WHEEL metadata.
        return tuple(os.environ["GDB_WHEEL_TAG"].split("-"))


setup(
    name="gdb-for-pwndbg",
    distclass=BinaryDistribution,
    cmdclass={"bdist_wheel": GdbWheel},
    version="@version@",
    url="https://github.com/pwndbg/pypi-for-pwndbg",
    description="Prebuilt GDB binaries for Pwndbg, ensuring reliable debugger integration, autocompletion, and IDE support.",
    long_description=(
        "This package provides GDB with Python support for [Pwndbg](https://pwndbg.re/). "
        "Install it in the Python environment you want to use, then run `gdb`. "
        "The Linux and Android wheels also include `gdbserver`.\n\n"
        "See the [build and installation instructions](https://github.com/pwndbg/pypi-for-pwndbg#readme) "
        "for supported platforms and Android requirements."
    ),
    long_description_content_type="text/markdown",

    package_dir={"": "src"},  # Optional

    packages=find_packages(where="src"),  # Required
    include_package_data=True,

    python_requires=">=3.10, <4",

    entry_points={
        "console_scripts": [
            "gdb=gdb_for_pwndbg.gdb:main",
            "gdbserver=gdb_for_pwndbg.gdbserver:main",
        ],
    },
    project_urls={
        "Bug Reports": "https://github.com/pwndbg/pypi-for-pwndbg/issues",
        "Source": "https://github.com/pwndbg/pypi-for-pwndbg/",
    },
)
