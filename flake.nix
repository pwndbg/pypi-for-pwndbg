{
  description = "gdb/lldb for pwndbg";

  nixConfig = {
    #    extra-substituters = [
    #      "https://pwndbg.cachix.org"
    #    ];
    #    extra-trusted-public-keys = [
    #      "pwndbg.cachix.org-1:HhtIpP7j73SnuzLgobqqa8LVTng5Qi36sQtNt79cD3k="
    #    ];
  };

  inputs = {
    nixpkgs.url = "https://channels.nixos.org/nixpkgs-unstable/nixexprs.tar.zst";
    debuginfod-zig.url = "github:pwndbg/debuginfod-zig/v1.0.2";
  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      debuginfod-zig,
      ...
    }:
    let
      forAllSystems = nixpkgs.lib.genAttrs nixpkgs.lib.systems.flakeExposed;
      lib = nixpkgs.lib;
      pythonVersions = [
        "310"
        "311"
        "312"
        "313"
        "314"
        "315"
      ];

      fun_gdb_wheel =
        pkgs: name:
        (lib.genAttrs pythonVersions (
          v:
          pkgs.callPackage ./gdb_for_pwndbg/wheel.nix {
            gdb_drv = pkgs.${name}.${v};
            patchelf = pkgs.buildPackages.patchelf_0_19_3;
          }
        ));
      # macOS, linux-musl: prebuilt CPython from python-build-standalone (CPython can't be cross-built
      # for macOS, nixpkgs' musl CPython cross build fails in its dependencies; gdb/lldb only need
      # headers + libpython), see python_pbs/
      targetPython =
        pkgs: v:
        if pkgs.stdenv.hostPlatform.isDarwin || pkgs.stdenv.hostPlatform.isMusl then
          pkgs.python-pbs.${v}
        else
          pkgs."python${v}";

      fun_gdb =
        pkgs:
        (lib.genAttrs pythonVersions (
          v:
          pkgs.callPackage ./gdb_for_pwndbg/gdb.nix {
            python3 = targetPython pkgs v;
            version = "18.1";
            pypiVersion = "18.1.0.post5";
            src = pkgs.fetchurl {
              url = "mirror://gnu/gdb/gdb-18.1.tar.xz";
              hash = "sha256-zZ/D/itHdDhA5CwVktPYf4MC6xhjnAuLS6CJgALiNI8=";
            };
          }
        ));
      fun_gdb_dev =
        pkgs:
        (lib.genAttrs pythonVersions (
          v:
          pkgs.callPackage ./gdb_for_pwndbg/gdb.nix {
            python3 = targetPython pkgs v;
            version = "18.0";
            pypiVersion = "18.0.0.dev251227";
            src = pkgs.fetchgit {
              url = "git://sourceware.org/git/binutils-gdb.git";
              rev = "de90570a8bacac3c75f70b45b94b643eecbe22f4"; # refs/heads/gdb-18-branch
              hash = "sha256-+PIOdY4Sk1pofWe0dL4bvZFcZeeqU2b1nQMHe02+GLQ=";
            };
          }
        ));

      fun_lldb_wheel =
        pkgs: name:
        (lib.genAttrs pythonVersions (
          v:
          pkgs.callPackage ./lldb_for_pwndbg/wheel.nix {
            lldb_drv = pkgs.${name}.${v};
            patchelf = pkgs.buildPackages.patchelf_0_19_3;
          }
        ));

      fun_lldb =
        pkgs:
        (lib.genAttrs pythonVersions (
          v:
          pkgs.callPackage ./lldb_for_pwndbg/lldb.nix {
            python3 = targetPython pkgs v;
            version = "23.1.6";
            pypiVersion = "23.1.6.post1";
            monorepoSrc = pkgs.fetchFromGitHub {
              owner = "llvm";
              repo = "llvm-project";
              rev = "llvmorg-23.1.6";
              hash = "sha256-zhZdCo2xbt9G9wKTsLsjDZcdA+zn+fi9ygd0hkNe3Rc=";
            };
            patches = [ ];
          }
        ));
      fun_lldb_dev =
        pkgs:
        (lib.genAttrs pythonVersions (
          v:
          pkgs.callPackage ./lldb_for_pwndbg/lldb.nix {
            python3 = targetPython pkgs v;
            version = "23.0.0git";
            pypiVersion = "23.0.0.dev260209";
            monorepoSrc = pkgs.fetchFromGitHub {
              owner = "llvm";
              repo = "llvm-project";
              rev = "fed9abcb4796507622bdd9e2e36bc80260a5197b"; # refs/heads/main
              hash = "sha256-xkfHSmcQIkobNu1khy6SGMYsgYvAg4bhDMgYAKQUKQ8=";
            };
          }
        ));

      overlay = (
        final: prev:
        let
          isLinux = final.stdenv.hostPlatform.isLinux;

          # Rebuild `pkg` with `portableStaticStdenv` as a self-contained static lib. Its own deps are
          # dropped: pass the ones needed via `.override` on `pkg` and re-add them with
          # `.overrideAttrs { propagatedBuildInputs = …; }` on the result.
          makeStatic =
            pkg:
            (pkg.override { stdenv = final.portableStaticStdenv; }).overrideAttrs {
              propagatedBuildInputs = [ ];
              buildInputs = [ ];
              doCheck = false;
            };
        in
        {
          # nixpkgs' zig 0.17 (runs on this set's host, i.e. the build machine when used as
          # `buildPackages.zig_glibc_2_28`), wrapped into our cc/bintools/stdenv. Patched: zig's
          # Mach-O linker gave consecutive binds to the same symbol the first one's addend, e.g.
          # boost.regex's character class names (pointers into one weak array) -> source-highlight's
          # static regexes throw at startup -> gdb aborts before main.
          zig_glibc_2_28 = prev.callPackage ./zig {
            zig = prev.zig_0_17.overrideAttrs (old: {
              patches = old.patches ++ [
                ./zig/patches/macho-bind-addend.patch
                ./zig/patches/macho-flat-namespace.patch
                ./zig/patches/elf-exe-version-script.patch
              ];
              # zig's behavior tests, slow and unrelated to the linker
              doInstallCheck = false;
            });
          };

          # Host stdenv with zig as CC (Linux: glibc 2.28, ppc64le: 2.32, loongarch64: 2.36; macOS: 11.0).
          # Unlike `buildPackages.zig_glibc_2_28.stdenv`, build/host/target platforms are correct here.
          portableStdenv = final.overrideCC final.stdenv final.buildPackages.zig_glibc_2_28.cc;

          # `portableStdenv` building static libraries only. Like `pkgsStatic`, the host platform gets
          # `isStatic = true` (packages default to static from it: zlib `shared`, openssl `static`,
          # ncurses/xz `enableStatic`, …) and the stdenv adds --enable-static/--disable-shared,
          # -DBUILD_SHARED_LIBS=OFF, -Ddefault_library=static. Unlike `pkgsStatic`: the libc stays
          # as configured (glibc; musl under `pkgsMusl`) and binaries are not linked with `-static`.
          # Side effect: native builds formally become cross (host != build), same as `pkgsStatic`.
          portableStaticStdenv = final.stdenvAdapters.makeStaticLibraries (
            final.portableStdenv.override {
              hostPlatform = lib.systems.elaborate {
                inherit (final.stdenv.hostPlatform) config;
                gcc = final.stdenv.hostPlatform.gcc or { };
                isStatic = true;
              };
            }
          );

          # A setup hook around `<prefix>install_name_tool`, which zig's stdenv provides on any host
          # (zig/bintools-darwin.nix). meta isn't part of the derivation.
          fixDarwinDylibNames = prev.fixDarwinDylibNames.overrideAttrs (old: {
            meta = old.meta // {
              platforms = old.meta.platforms ++ lib.platforms.linux;
            };
          });

          # python-build-standalone for macOS and linux-musl (see `targetPython`)
          python-pbs =
            let
              arch = final.stdenv.hostPlatform.parsed.cpu.name;
              triple =
                if final.stdenv.hostPlatform.isDarwin then "${arch}-apple-darwin" else "${arch}-unknown-linux-musl";
              pbs =
                tag: version: sha256:
                final.callPackage ./python_pbs {
                  pythonVersion = lib.versions.majorMinor version;
                  inherit version;
                  sha256 = sha256.${triple};
                  url = "https://github.com/astral-sh/python-build-standalone/releases/download/${tag}/cpython-${version}%2B${tag}-${triple}-install_only_stripped.tar.gz";
                };
            in
            {
              # last release with 3.10
              "310" = pbs "20261009" "3.10.22" {
                "aarch64-apple-darwin" = "056952e8ee266df0dc4e595a88a0d691efe0d6af7cd9e772b89e5efd276ead79";
                "x86_64-apple-darwin" = "7c579c3d9913a36b86a63772704cc08960de9b819b8915455218a536dbd4f3f2";
                "aarch64-unknown-linux-musl" = "7e6c860e0f755f173d5e3e3ab139cdb2962d9273920423f322ef7ef8059b0c17";
                "x86_64-unknown-linux-musl" = "21b3ba59c9564f7e87d647a46d20ceca068979796e5dc5a70ef4009aad92efc0";
              };
              "311" = pbs "20261124" "3.11.18" {
                "aarch64-apple-darwin" = "e9840948169972436f80241773458cdb95923a639f652c01bdc3f1066e45f113";
                "x86_64-apple-darwin" = "3dd4e8c5fb66e8fa9bfcf5cb79d1c199d95aa04e93f9eedcc341e9622812165f";
                "aarch64-unknown-linux-musl" = "c93c170dc626ca9be0b04f9796d06c64c73e26625b74d41da2631240a4c401f4";
                "x86_64-unknown-linux-musl" = "f02ac421d90d5168d956d058c4cf22ea4dab8c727f8387099bff488af1cc39b7";
              };
              "312" = pbs "20261124" "3.12.16" {
                "aarch64-apple-darwin" = "9d6d9d0d85feda3f9cb4eb3e048f0fed21ed280feda087927eaa4fbc7124826f";
                "x86_64-apple-darwin" = "6d7ef4efa1adf65f312e6e865040ce03ef8a4bd7e1b45415193295c9ffc0dbdd";
                "aarch64-unknown-linux-musl" = "58c596296e8d5a60474e04ff2d9ae601d706860cde2e5a92f065c57d2ce90b2b";
                "x86_64-unknown-linux-musl" = "da7afb8381ddd5c4356c9c09cd54fe2f79f868c181f04df94264e7965f472db7";
              };
              "313" = pbs "20261124" "3.13.18" {
                "aarch64-apple-darwin" = "296f0903cccda15a5c9d3d8393cd2204718aeffd9b095a00f812d75c7b1c0967";
                "x86_64-apple-darwin" = "bb16e167ec9e38368118ce3e43ba2c7852fea2cdba16e1852555a8997747f78a";
                "aarch64-unknown-linux-musl" = "e057c4cc569f259d3435de376e5d88b7ed01055de17f6e5274aca2ad44258ffd";
                "x86_64-unknown-linux-musl" = "a303b0eb46eed7e2f23ff38f4a0237f02f2954cf2e909b27dc4dc582b099ad50";
              };
              "314" = pbs "20261124" "3.14.10" {
                "aarch64-apple-darwin" = "81fca81fcc8a715288fd12286b66bbdaaf4a0db6818bc91826ddbcffae2ac2cf";
                "x86_64-apple-darwin" = "8198777467d9d3900417dc1cfd9d512956deaebabe293d08aea5cfa5c70d6957";
                "aarch64-unknown-linux-musl" = "802d7af9b1cc34dd7c244fd779f942766fc5bc4b0552dce04761a182b8b46d95";
                "x86_64-unknown-linux-musl" = "2a72041fae1fad4084e976a86ea64c0afec3d3b8ef76042d7e98c99d11032710";
              };
              "315" = pbs "20261124" "3.15.2" {
                "aarch64-apple-darwin" = "2cc8874f034f7a0deff879530020108ebe6d318f5e8c6689673a866ab5fb7fdc";
                "x86_64-apple-darwin" = "f076837c5fb804e6f200841c3be3b2050633f7e19ea97934f81fd9727ada6b71";
                "aarch64-unknown-linux-musl" = "64786e91bbd687c003c3e6b3dc4a616bc379164dd923f3b38745af650df1eca6";
                "x86_64-unknown-linux-musl" = "2f3a1407f26d14938b592de39195e0de78de501268beac14dbc8be3b14b9c6e4";
              };
            };

          # 3.15 dropped configure's `RUNSHARED=` reset for cross builds (3.14 still has it), so the
          # build python runs with LD_LIBRARY_PATH pointing at the target libpython. glibc skips a
          # foreign-arch lib, but a foreign byte order is fatal: s390x fails in `checksharedmods`.
          # Upstream: https://github.com/python/cpython/issues/160924 (fix: PR #161321).
          # nixpkgs dropped python310 in 26.05: build it with the current cpython expression. The
          # 3.10-only patches it no longer ships come from nixos-25.11, its last release with 3.10.
          python310 =
            prev.python310 or (
              let
                patch =
                  path: hash:
                  prev.fetchurl {
                    name = baseNameOf path;
                    url = "https://raw.githubusercontent.com/NixOS/nixpkgs/b6018f87da91d19d0ab4cf979885689b469cdd41/pkgs/development/interpreters/python/cpython/${path}";
                    inherit hash;
                  };
              in
              (prev.python311.override {
                self = final.__splicedPackages.python310;
                sourceVersion = {
                  major = "3";
                  minor = "10";
                  patch = "19";
                  suffix = "";
                };
                hash = "sha256-yPSlllciAdgd19+R9w4XfhmnDx1ImWi1S1+78pqXwHY=";
                noldconfigPatch = patch "3.10/no-ldconfig.patch" "sha256-AaneOmdIHDHbH67pkMxshUCt/nZDCg1mwhQ7ubZ0i/4=";
              }).overrideAttrs
                (
                  old:
                  lib.optionalAttrs prev.stdenv.hostPlatform.isDarwin {
                    # with clang: 25.11's distutils C++ patch for 3.7-3.10 (newer nixpkgs fall back to
                    # bugs.python.org's for < 3.11) and its macOS Tcl/Tk lookup patch for 3.9-3.10
                    patches =
                      map (
                        p:
                        if (p.name or "") == "python-3.x-distutils-C++.patch" then
                          patch "3.7/python-3.x-distutils-C++.patch" "sha256-WqArTEerQRw0jBSbG1jAmwV0NUPZVOkDQ3o1vYTq/uY="
                        else
                          p
                      ) old.patches
                      ++ [ (patch "3.9/darwin-tcl-tk.patch" "sha256-HA5/OwvxALNsB+0MJDqiAQC+kbRZYpKyZC5TTYEMYtQ=") ];
                  }
                )
            );

          python315 = prev.python315.overrideAttrs (
            old:
            lib.optionalAttrs (prev.stdenv.hostPlatform != prev.stdenv.buildPlatform) {
              makeFlags = (old.makeFlags or [ ]) ++ [ "RUNSHARED=" ];
            }
          );

          # For the wheels. patchelf >= 0.18 (still in 0.19.3 and master) builds the extra LOAD in
          # shiftFile() from the split segment's raw p_offset/p_paddr/p_vaddr, without rdi(): on a
          # foreign-endian file (s390x on aarch64/x86_64) it gets a garbage offset and llvm-strip
          # fails with "program header with offset 0xf0e920ffffde1610 ... goes past the end".
          # Upstream: https://github.com/NixOS/patchelf/issues/680
          patchelf_0_19_3 = prev.patchelf.overrideAttrs (old: {
            version = "0.19.3";
            src = prev.fetchurl {
              url = "https://github.com/NixOS/patchelf/releases/download/0.19.3/patchelf-0.19.3.tar.bz2";
              hash = "sha256-INviPp28StdpB4qGetACwEKXoGn/k8lftyJC3VXU3W8=";
            };
            postPatch = (old.postPatch or "") + ''
              substituteInPlace src/patchelf.cc \
                --replace-fail 'phdrs.at(splitIndex).p_offset - ' 'rdi(phdrs.at(splitIndex).p_offset) - ' \
                --replace-fail 'phdrs.at(splitIndex).p_paddr - ' 'rdi(phdrs.at(splitIndex).p_paddr) - ' \
                --replace-fail 'phdrs.at(splitIndex).p_vaddr - ' 'rdi(phdrs.at(splitIndex).p_vaddr) - '
            '';
          });

          # lldb's Python type annotations need swig >= 4.5.0 (nixpkgs ships 4.3.1).
          swig_4_5_0 = prev.swig.overrideAttrs (old: {
            version = "4.5.0";
            src = prev.fetchFromGitHub {
              owner = "swig";
              repo = "swig";
              rev = "v4.5.0";
              hash = "sha256-NXN3Zx66PNpYNuFVCalHymb/GW0cUi5drjIXNOVMgb8=";
            };
          });

          zlib-static = makeStatic prev.zlib;
          # zstdgrep (unused) gets grep's store path; a grep built for the host would drag in more
          # host packages (for macOS on Linux: bash and Apple's libiconv, which don't build there)
          zstd-static = makeStatic (prev.zstd.override { gnugrep = final.buildPackages.gnugrep; });
          xz-static = makeStatic prev.xz;
          # gmp 6.3.0's longlong.h spells LoongArch's 128-bit type `__int128__`, which only GCC
          # accepts, not clang/zig (mpfr's copy of it already says `__int128`).
          gmp-static = (makeStatic prev.gmp).overrideAttrs (
            old:
            lib.optionalAttrs final.stdenv.hostPlatform.isLoongArch64 {
              env = (old.env or { }) // {
                NIX_CFLAGS_COMPILE = toString [
                  (old.env.NIX_CFLAGS_COMPILE or "")
                  "-D__int128__=__int128"
                ];
              };
            }
            # x86_64 asm has 1-byte X86_64_RELOC_BRANCH relocations that zig's Mach-O linker rejects
            # ("invalid length of 1"); gdb only needs gmp for expression arithmetic. A fat build
            # needs the asm.
            // lib.optionalAttrs (final.stdenv.hostPlatform.isDarwin && final.stdenv.hostPlatform.isx86_64) {
              configureFlags = map (f: if f == "--enable-fat" then "--disable-fat" else f) old.configureFlags ++ [
                "--disable-assembly"
              ];
            }
          );
          libipt-static = makeStatic prev.libipt;
          # GNU libiconv for whoever depends on it (also via libxml2-static, e.g. lldb):
          # - iconv.h via `-I`: zig puts its own libc headers before cc-wrapper's `-isystem` dirs,
          #   and they have an iconv.h (glibc's / macOS's: iconv_open, not libiconv_open). In its
          #   own dir, as clang drops a `-I` that is also given as `-isystem`.
          # - `-liconv` as a compiler link flag: nixpkgs' hook puts it into NIX_LDFLAGS, which
          #   cc-wrapper passes on as `-Wl,-liconv`; zig's Mach-O linker rejects `-l` there
          libiconv-static = (makeStatic prev.libiconvReal).overrideAttrs (old: {
            postInstall = (old.postInstall or "") + ''
              mkdir $out/include/gnu-iconv
              mv $out/include/iconv.h $out/include/gnu-iconv/
            '';
            setupHooks = [
              (prev.path + "/pkgs/build-support/setup-hooks/role.bash")
              (prev.writeText "libiconv-setup-hook.sh" ''
                if [ -z "''${dontAddExtraLibs-}" ]; then
                    getHostRole
                    export NIX_CFLAGS_COMPILE''${role_post}+=" -I@out@/include/gnu-iconv"
                    export NIX_CFLAGS_LINK''${role_post}+=" -liconv"
                fi
              '')
            ];
          });
          # Terminal descriptions compiled into the library (`--with-fallbacks`), for systems
          # without a terminfo database (minimal containers, ...). The database on disk (the
          # FHS/NixOS dirs nixpkgs configures for static builds, $TERMINFO, ~/.terminfo) is still
          # searched first: e.g. kitty/ghostty set TERM=xterm-kitty/xterm-ghostty and ship their
          # own entries, which ncurses has only as `kitty`/`ghostty`.
          ncurses-static = (makeStatic prev.ncurses).overrideAttrs (old: {
            configureFlags = old.configureFlags ++ [
              "--with-fallbacks=${
                lib.concatStringsSep "," [
                  "xterm"
                  "xterm-256color"
                  "xterm-color"
                  "xterm-direct"
                  "screen"
                  "screen-256color"
                  "tmux"
                  "tmux-256color"
                  "linux"
                  "vt100"
                  "vt102"
                  "vt220"
                  "ansi"
                  "dumb"
                  "rxvt"
                  "rxvt-256color"
                  "alacritty"
                  "foot"
                  "wezterm"
                  "kitty"
                  "ghostty"
                  "contour"
                  "st-256color"
                  "putty"
                  "putty-256color"
                  "konsole"
                  "konsole-256color"
                  "gnome"
                  "gnome-256color"
                  "vte"
                  "vte-256color"
                  "iterm"
                  "iterm2"
                  "nsterm" # also nsterm-256color, an alias
                  "mintty"
                  "cygwin"
                ]
              }"
              # the fallback entries are generated with the build machine's tic/infocmp
              "--with-tic-path=${final.buildPackages.ncurses}/bin/tic"
              "--with-infocmp-path=${final.buildPackages.ncurses}/bin/infocmp"
              # only the libraries are used (no tic/tput/..., no terminfo files in $out)
              "--without-progs"
              "--without-tests"
              "--disable-db-install"
            ];
          });
          expat-static = makeStatic prev.expat;
          nghttp2-static = makeStatic prev.nghttp2;
          mpfr-static = (makeStatic (prev.mpfr.override { gmp = final.gmp-static; })).overrideAttrs {
            propagatedBuildInputs = [ final.gmp-static ];
          };

          # Only Boost.Regex (all source-highlight needs). zig is clang, but its wrapper isn't flagged
          # `isClang`, so pick b2's clang toolset by hand and stop clang.jam from adding its own
          # `--target=…`: it would override zig's `-target …gnu.2.28`. Boost < 1.91: nixpkgs' patch
          # (applied there only for `isClang`); >= 1.91: clang.jam's `<triple>none` option.
          boost-static =
            let
              onlyRegex = builtins.replaceStrings [ "--without-python" ] [ "--with-regex" ];
              isClang = final.portableStaticStdenv.cc.isClang or false;
              # start of the clang block in nixpkgs' user-config.jam (the gcc block looks the same)
              clangCross = "using clang : cross : ${final.portableStaticStdenv.cc.targetPrefix}c++\n  : ";
            in
            (makeStatic (prev.boost.override { toolset = "clang"; })).overrideAttrs (old: {
              patches =
                old.patches
                ++ lib.optional (!isClang && lib.versionOlder old.version "1.91") (
                  prev.path + "/pkgs/development/libraries/boost/fix-clang-target.patch"
                );
              # user-config.jam is written by nixpkgs' preConfigure
              postConfigure =
                (old.postConfigure or "")
                + lib.optionalString (!isClang && lib.versionAtLeast old.version "1.91") ''
                  substituteInPlace user-config.jam --replace-fail \
                    ${lib.escapeShellArg "${clangCross}<archiver>"} \
                    ${lib.escapeShellArg "${clangCross}<triple>none <archiver>"}
                '';
              buildPhase = onlyRegex old.buildPhase;
              installPhase = onlyRegex old.installPhase;
            });

          sourceHighlight-static =
            (makeStatic (prev.sourceHighlight.override { boost = final.boost-static; })).overrideAttrs
              (old: {
                # gdb links libsource-highlight.a, which needs libboost_regex.a
                propagatedBuildInputs = [ final.boost-static ];
                # C++17 drops `register`; nixpkgs adds this upstream patch only for `isClang`
                patches =
                  old.patches
                  ++ lib.optional (!(final.portableStaticStdenv.cc.isClang or false)) (
                    prev.fetchpatch {
                      name = "remove-register-keyword";
                      url = "https://git.savannah.gnu.org/cgit/src-highlite.git/patch/?id=416b39758dba2c74515584514a959ad1b0ad50d1";
                      hash = "sha256-R5A7IGHhU82EqceMCsuNBanhRz4dFVqiaH8637dr7jw=";
                      includes = [ "lib/*" ];
                    }
                  );
              });

          libxml2-static = (makeStatic prev.libxml2).overrideAttrs (
            # macOS has no iconv in libc
            lib.optionalAttrs final.stdenv.hostPlatform.isDarwin {
              propagatedBuildInputs = [ final.libiconv-static ];
            }
          );

          libedit-static =
            (makeStatic (prev.libedit.override { ncurses = final.ncurses-static; })).overrideAttrs
              (old: {
                propagatedBuildInputs = [ final.ncurses-static ];
                # musl's wchar_t is ISO 10646, but only gcc pre-includes the stdc-predef.h that
                # says so; nixpkgs defines it for musl only with `stdenv.cc.isClang` (not zig's)
                env =
                  old.env
                  // lib.optionalAttrs final.stdenv.hostPlatform.isMusl {
                    NIX_CFLAGS_COMPILE = "-D__STDC_ISO_10646__=201103L";
                  };
              });

          # OpenSSL without DSO/engine support for static linking into liblldb.so.
          # - no-engine/no-dso: avoid dlopen dependency (-Wl,-z,defs issue)
          openssl-static =
            let
              noEngine =
                old:
                (
                  {
                    configureFlags = (old.configureFlags or [ ]) ++ [
                      "no-engine"
                      "no-dso"
                    ];

                    # Default CA locations (curl uses them, `--with-ca-fallback`) for systems
                    # without Nix: nixpkgs' patch points at /etc/ssl/certs/ca-certificates.crt
                    # (Linux) / the Nix profile (macOS), and the default dir is in the Nix store.
                    # One file, but the dir may be a `:`-separated list of hashed cert dirs:
                    # - file: RHEL 7/8 (no hashed dir there), also RHEL 9, Fedora, Amazon Linux
                    # - /etc/ssl/certs: Debian, Ubuntu, Arch, openSUSE, Fedora, Amazon Linux 2023
                    # - .../directory-hash: RHEL 9
                    # - macOS: the system bundle
                    # NIX_SSL_CERT_FILE, SSL_CERT_FILE, SSL_CERT_DIR still take precedence.
                    postPatch =
                      (old.postPatch or "")
                      + (
                        let
                          file =
                            if final.stdenv.hostPlatform.isDarwin then
                              "/etc/ssl/cert.pem"
                            else
                              "/etc/pki/tls/certs/ca-bundle.crt";
                          dirs = [
                            "/etc/ssl/certs"
                          ]
                          ++ lib.optionals final.stdenv.hostPlatform.isLinux [
                            "/etc/pki/ca-trust/extracted/pem/directory-hash"
                          ];
                        in
                        ''
                          sed -i include/internal/common.h \
                            -e 's|^#define X509_CERT_FILE "/[^"]*"$|#define X509_CERT_FILE "${file}"|' \
                            -e 's|^#define X509_CERT_DIR OPENSSLDIR "/certs"$|#define X509_CERT_DIR "${lib.concatStringsSep ":" dirs}"|'
                          grep -q '^#define X509_CERT_FILE "${file}"$' include/internal/common.h
                          grep -q '^#define X509_CERT_DIR "${lib.concatStringsSep ":" dirs}"$' include/internal/common.h
                        ''
                      );
                  }
                  // lib.optionalAttrs isLinux {
                    configureScript =
                      if final.stdenv.hostPlatform.isAarch32 then
                        "${old.configureScript} -mcpu=baseline"
                      else if final.stdenv.hostPlatform.isx86_32 then
                        "${old.configureScript} -DBROKEN_CLANG_ATOMICS"
                      else
                        old.configureScript;
                  }
                  # nixpkgs 26.11 dropped this one from its platform table (x86_64-darwin)
                  // lib.optionalAttrs (final.stdenv.hostPlatform.isDarwin && final.stdenv.hostPlatform.isx86_64) {
                    configureScript = "./Configure darwin64-x86_64-cc";
                  }
                );
            in
            (makeStatic (
              prev.openssl.override {
                # it re-signs aarch64-darwin binaries with cctools' tools (Darwin-only); static
                # archives need no signature
                removeReferencesTo = final.buildPackages.removeReferencesTo.override { signingUtils = ""; };
              }
            )).overrideAttrs
              noEngine;

          libcurl-static =
            let
              args = {
                openssl = final.openssl-static;
                nghttp2 = final.nghttp2-static;
                zlib = final.zlib-static;
                zstd = final.zstd-static;

                zlibSupport = true;
                zstdSupport = true;
                opensslSupport = true;
                http2Support = true;

                brotliSupport = false;
                gssSupport = false;
                http3Support = false;
                websocketSupport = false;
                ldapSupport = false;
                idnSupport = false;
                pslSupport = false;
                scpSupport = false;
              };
              propagatedBuildInputs = [
                final.nghttp2-static
                final.openssl-static
                final.zlib-static
                final.zstd-static
              ];
            in
            if isLinux then
              (makeStatic (prev.curl.override args)).overrideAttrs { inherit propagatedBuildInputs; }
            else
              # NOTE: On macOS, using fully static libcurl with LLDB fails for unknown reasons.
              # LLDB crashes or fails to link — possibly missing Apple SDK frameworks
              # (e.g. Security, CoreFoundation) that aren't pulled in transitively,
              # or libcurl.pc missing required flags. Using dynamic curl with static deps for now
              # (built with zig like everything else).
              (prev.curl.override (args // { stdenv = final.portableStdenv; })).overrideAttrs (old: {
                inherit propagatedBuildInputs;
                buildInputs = [ ];
                # Verify certificates with the system trust store (SecTrust: Keychain, MDM, trust
                # settings), not only the bundle in /etc/ssl/cert.pem (see openssl-static). It is
                # on whenever the application sets no CA file/path, as LLVM's debuginfod client.
                configureFlags = old.configureFlags ++ [ "--with-apple-sectrust" ];
              });

          gdb-for-pwndbg = fun_gdb final;
          wheel-gdb-for-pwndbg = fun_gdb_wheel final "gdb-for-pwndbg";

          gdb_dev-for-pwndbg = fun_gdb_dev final;
          wheel-gdb_dev-for-pwndbg = fun_gdb_wheel final "gdb_dev-for-pwndbg";

          lldb-for-pwndbg = fun_lldb final;
          wheel-lldb-for-pwndbg = fun_lldb_wheel final "lldb-for-pwndbg";

          lldb_dev-for-pwndbg = fun_lldb_dev final;
          wheel-lldb_dev-for-pwndbg = fun_lldb_wheel final "lldb_dev-for-pwndbg";
        }
      );
      overlay_flat =
        final: prev:
        let
          debuginfod = debuginfod-zig.overlays.default final prev;
        in
        debuginfod
        // (overlay final prev)
        // {
          # debuginfod-zig targets macOS `darwinSdkVersion`; match zig's stdenv (macOS 11.0)
          libdebuginfod-zig-static = debuginfod.libdebuginfod-zig-static.overrideAttrs (
            old:
            lib.optionalAttrs final.stdenv.hostPlatform.isDarwin {
              zigBuildFlags = map (
                f:
                if lib.hasPrefix "-Dtarget=" f then
                  "-Dtarget=${final.stdenv.hostPlatform.parsed.cpu.name}-macos.11.0"
                else
                  f
              ) old.zigBuildFlags;
            }
          );
        };

      # Cross builds for macOS (e.g. `pkgsCross.aarch64-darwin` on Linux): nixpkgs' darwin cross
      # stdenv (clang + cctools + apple-sdk) doesn't even evaluate on Linux (cctools is Darwin-only;
      # infinite recursion through apple-sdk -> libiconv -> compiler-rt -> python3), so use zig,
      # which brings its own libSystem stubs and Mach-O linker (zig/default.nix).
      replaceCrossStdenv =
        { buildPackages, baseStdenv }:
        if baseStdenv.hostPlatform.isDarwin then
          baseStdenv.override {
            extraBuildInputs = [ ];
            cc = buildPackages.zig_glibc_2_28.cc;
          }
        else
          baseStdenv;

      fun_pkgs =
        args:
        import nixpkgs (
          {
            overlays = [
              overlay_flat
            ];
          }
          // args
          // {
            config = {
              inherit replaceCrossStdenv;
            }
            // (args.config or { });
          }
        );
    in
    {
      overlays.default = overlay_flat;
      packages = forAllSystems (
        system:
        let
          pkgs = fun_pkgs { inherit system; };
        in
        {
          gdb-for-pwndbg = pkgs.gdb-for-pwndbg;
          wheel-gdb-for-pwndbg = pkgs.wheel-gdb-for-pwndbg;

          gdb_dev-for-pwndbg = pkgs.gdb_dev-for-pwndbg;
          wheel-gdb_dev-for-pwndbg = pkgs.wheel-gdb_dev-for-pwndbg;

          lldb-for-pwndbg = pkgs.lldb-for-pwndbg;
          wheel-lldb-for-pwndbg = pkgs.wheel-lldb-for-pwndbg;

          lldb_dev-for-pwndbg = pkgs.lldb_dev-for-pwndbg;
          wheel-lldb_dev-for-pwndbg = pkgs.wheel-lldb_dev-for-pwndbg;

          # the (patched) zig every target is built with; runs on the build machine, so one
          # derivation for all of them (cached on its own in CI, see .github/workflows)
          zig = pkgs.buildPackages.zig_glibc_2_28.zig;

          pkgsCross = pkgs.pkgsCross // {
            # Gone from nixpkgs along with x86_64-darwin support (26.11); our macOS toolchain is zig
            # (see `replaceCrossStdenv`), which doesn't need nixpkgs' Darwin bootstrap. The flags
            # only lift nixpkgs' refusals (meta.platforms no longer lists x86_64-darwin).
            x86_64-darwin = fun_pkgs {
              localSystem = system;
              crossSystem = {
                config = "x86_64-apple-darwin";
                xcodePlatform = "MacOSX";
              };
              config = {
                allowDeprecatedx86_64Darwin = "force";
                allowUnsupportedSystem = true;
              };
            };
          };

          libcurl-static = pkgs.libcurl-static;
        }
      );
      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt-tree);
    };
}
