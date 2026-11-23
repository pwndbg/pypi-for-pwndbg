# Sourced by the zig cc wrapper (cc.nix) for Mach-O targets: zig's linker has no
# `-sectcreate <segment> <section> <file>` (LLDB embeds its Info.plist this way). The same section
# comes from an object file made of the file's contents, linked in its place.
#
# sectcreate_rewrite <zig> <target> <args...> sets `rewritten` to the args, with
#   -Wl,-sectcreate,<seg>,<sect>,<file>
#   -Xlinker -sectcreate -Xlinker <seg> -Xlinker <sect> -Xlinker <file>
# replaced by such an object.

sectcreate_object() { # <zig> <target> <seg> <sect> <file>
    local file=$5 dir obj
    case "$file" in /*) ;; *) file=$PWD/$file ;; esac
    dir=$(mktemp -d "${TMPDIR:-/tmp}/sectcreate.XXXXXX") || return 1
    obj=$dir/section.o
    printf '.section %s,%s,regular,no_dead_strip\n.incbin "%s"\n' "$3" "$4" "$file" |
        "$1" cc -target "$2" -c -x assembler - -o "$obj" || return 1
    rewritten+=("$obj")
}

sectcreate_rewrite() {
    local zig=$1 target=$2 arg seg sect file
    local -a pending=()
    local want=0 xlinker=0
    shift 2
    rewritten=()
    for arg; do
        if [ "$xlinker" = 1 ]; then
            xlinker=0
            if [ "$want" -gt 0 ]; then
                pending+=("$arg")
                want=$((want - 1))
                if [ "$want" = 0 ]; then
                    sectcreate_object "$zig" "$target" "${pending[@]}" || return 1
                    pending=()
                fi
            elif [ "$arg" = -sectcreate ]; then
                want=3
            else
                rewritten+=(-Xlinker "$arg")
            fi
            continue
        fi
        case "$arg" in
        -Xlinker) xlinker=1 ;;
        -Wl,-sectcreate,*)
            IFS=, read -r _ seg sect file <<<"${arg#-Wl,}"
            sectcreate_object "$zig" "$target" "$seg" "$sect" "$file" || return 1
            ;;
        *) rewritten+=("$arg") ;;
        esac
    done
}
