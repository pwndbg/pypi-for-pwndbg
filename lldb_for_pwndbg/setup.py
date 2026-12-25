import os
from setuptools import Distribution, find_packages, setup
from setuptools.command.bdist_wheel import bdist_wheel


class BinaryDistribution(Distribution):
    def has_ext_modules(self):
        return True


class LldbWheel(bdist_wheel):
    def get_tag(self):
        # Cross-compiling: use the target tag in both the filename and WHEEL.
        return tuple(os.environ["LLDB_WHEEL_TAG"].split("-"))


setup(
    name="lldb-for-pwndbg",
    distclass=BinaryDistribution,
    cmdclass={"bdist_wheel": LldbWheel},
    version="@version@",
    url="https://github.com/pwndbg/pypi-for-pwndbg",
    description="Prebuilt LLDB binaries for Pwndbg, ensuring reliable debugger integration, autocompletion, and IDE support.",

    package_dir={"": "src"},  # Optional

    packages=find_packages(where="src"),  # Required
    include_package_data=True,

    python_requires=">=3.10, <4",
    entry_points={
        "console_scripts": [
            "lldb=lldb_for_pwndbg.lldb:main",
            "lldb-server=lldb_for_pwndbg.lldb_server:main",
        ],
    },
    project_urls={
        "Bug Reports": "https://github.com/pwndbg/pypi-for-pwndbg/issues",
        "Source": "https://github.com/pwndbg/pypi-for-pwndbg/",
    },
)
