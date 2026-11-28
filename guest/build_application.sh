#!/bin/sh
# SPDX-License-Identifier: Apache-2.0

set -eu

if [ "$#" -ne 11 ] || [ -z "$1" ] || [ -z "$2" ]; then
    printf '%s\n' 'Usage: make application APP_DIR=path APP_MAIN=unit' >&2
    exit 2
fi
case "$2" in
    *[!a-zA-Z0-9_-]*)
        printf '%s\n' 'APP_MAIN must be an Ada source basename without its extension' >&2
        exit 2
        ;;
esac

app_dir=$(cd "$1" && pwd)
main=$2
output=$3
target=$4
tool_path() {
    case "$1" in
        /*) printf '%s\n' "$1" ;;
        */*) printf '%s/%s\n' "$PWD" "$1" ;;
        *) printf '%s\n' "$1" ;;
    esac
}

rts=$(tool_path "$5")
ada=$(tool_path "$6")
binder=$(tool_path "$7")
link=$(tool_path "$8")
opt=$(tool_path "$9")
shift 9
compiler=$1
clang=$(tool_path "$2")
runtime_dir=$PWD/src
exception_dir=$PWD/exception_runtime
task_dir=$PWD/task_runtime
zfp=${GNAT_ZFP_RTS:-}
if [ -n "$zfp" ]; then
    zfp=$(cd "$zfp" && pwd)
fi

if [ ! -f "$app_dir/$main.adb" ]; then
    printf 'Missing Ada main source %s\n' "$app_dir/$main.adb" >&2
    exit 2
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM

(
    cd "$work"

    checks=-gnatp
    passes='internalize,default<Oz>,lower-switch'
    entry=main
    profile=$rts
    if [ "${MODULE_ENTRY:-}" = 1 ]; then
        if [ "$profile" = adapx-tasking ]; then
            printf '%s\n' 'Task partitions require their own boot image' >&2
            exit 2
        fi
        entry=adapx_module_start
        "$clang" --target="$target" -ffreestanding -Wall -Wextra -Werror \
            -O1 -S -emit-llvm "$runtime_dir/module_start.c" -o module_start.ll
    fi
    if [ "$profile" = adapx-eh ] || [ "$profile" = adapx-tasking ]; then
        if [ -z "$zfp" ]; then
            driver=$(realpath "$(command -v "$ada")")
            zfp=${driver%/bin/*}/lib/rts-zfp
        fi
        if [ ! -f "$zfp/adainclude/system.ads" ]; then
            printf '%s\n' 'Set GNAT_ZFP_RTS to the installed GNAT LLVM rts-zfp directory' >&2
            exit 1
        fi
        rts=$work/rts
        mkdir -p "$rts/adainclude" "$rts/adalib"
        cp -RL "$zfp/adainclude/." "$rts/adainclude/"
        checks=
        passes='internalize,globaldce,lower-switch'
        printf '%s\n' '--  AdaPX (2026-11-28): configure the guest runtime profile.' > checked-system.ads
        sed -e '/pragma Restrictions (No_Exception_Propagation);/d' \
            -e 's/pragma Restrictions (No_Finalization);/pragma Restrictions (No_Tagged_Type_Registration);/' \
            -e 's/Configurable_Run_Time     : constant Boolean := True;/Configurable_Run_Time     : constant Boolean := False;/' \
            "$zfp/adainclude/system.ads" >> checked-system.ads
        cp "$exception_dir"/*.ad? "$rts/adainclude/"
        if [ "$profile" = adapx-tasking ]; then
            entry=adapx_task_start
            task_count=${APP_TASKS:-4}
            case "$task_count" in
                [1-8]) ;;
                *) printf '%s\n' 'APP_TASKS must be an integer from 1 through 8' >&2; exit 2 ;;
            esac
            cat "$task_dir/profile.adc" > task_profile.adc
            printf 'pragma Restrictions (Max_Tasks => %s);\n' "$task_count" \
                >> task_profile.adc
            sed '/pragma Restrictions (No_Tasking);/d' \
                checked-system.ads > "$rts/adainclude/system.ads"
            cp "$task_dir"/*.ad? "$rts/adainclude/"
        else
            cp checked-system.ads "$rts/adainclude/system.ads"
        fi

        for unit in system.ads ada.ads interfac.ads s-stoele.ads \
            s-unstyp.ads s-parame.ads s-secsta.adb a-except.adb \
            s-assert.adb a-assert.adb a-tags.adb s-finroo.ads a-finali.ads \
            s-finpri.adb s-soflin.adb s-stopoo.adb s-pooglo.adb \
            s-stposu.adb a-undesu.adb; do
            "$ada" --RTS="$rts" --target="$target" -gnatg -gnatwe -gnatp \
                -O1 -fno-unroll-loops -S -emit-llvm \
                "$rts/adainclude/$unit" -o "${unit%.*}.ll"
        done
        "$clang" --target="$target" -ffreestanding -Wall -Wextra -Werror \
            -fno-unroll-loops -O1 -c -emit-llvm \
            "$exception_dir/exception_runtime.c" -o exception_runtime.bc
    fi
    if [ "$profile" = adapx-tasking ]; then
        for unit in s-taskin.ads s-tasres.ads s-tasinf.ads \
            s-tarest.adb s-taprob.adb s-tposen.adb s-tpoben.adb s-tpobop.adb \
            s-reldel.adb \
            a-reatim.adb a-retide.adb; do
            "$ada" --RTS="$rts" --target="$target" -gnatg -gnatwe -gnatp \
                -gnatec=task_profile.adc -O1 -fno-unroll-loops -S -emit-llvm \
                "$rts/adainclude/$unit" -o "${unit%.*}.ll"
        done
        "$clang" --target="$target" -ffreestanding -Wall -Wextra -Werror \
            -fexceptions -fno-unroll-loops -O1 -S -emit-llvm \
            "$task_dir/task_start.c" -o task_start.ll
    fi

    compile() {
        source=$1
        shift
        basename=${source##*/}
        if [ "$profile" = adapx-tasking ]; then
            set -- "$@" -gnatec=task_profile.adc
        fi
        "$ada" --RTS="$rts" --target="$target" -gnat2022 -gnatwa -gnatwe \
            ${checks:+"$checks"} -gnatN "$@" \
            -O1 -fno-unroll-loops -I"$runtime_dir" -I"$app_dir" \
            -S -emit-llvm "$source" -o "${basename%.*}.ll"
    }

    if [ "$profile" = adapx-tasking ]; then
        compile "$task_dir/adapx_rt-serial_scheduling.adb" -gnatyg -gnatp
    else
        compile "$runtime_dir/adapx_rt-serial_scheduling.adb" -gnatyg -gnatp
    fi

    for unit in adapx_rt adapx_rt-serial adapx_rt-console adapx_rt-storage adapx_rt-shared adapx_rt-launch adapx_rt-module; do
        compile "$runtime_dir/$unit.adb" -gnatyg -gnatp
    done
    for api in adapx_rt-machine adapx_rt-processes; do
        compile "$runtime_dir/$api.ads" -gnatyg -gnatp
    done
    for spec in "$app_dir"/*.ads; do
        [ -f "$spec" ] || continue
        [ ! -f "${spec%.ads}.adb" ] || continue
        compile "$spec" -gnatyg
    done
    for body in "$app_dir"/*.adb; do
        compile "$body" -gnatyg
    done

    "$binder" --RTS="$rts" -x "$main.ali"
    compile "b~$main.adb"
    "$link" ./*.ll -o linked.bc
    if [ "$profile" = adapx-tasking ]; then
        # Linking the guest raise routines earlier would let LLVM infer
        # nounwind and drop Ada exception edges before GDP lowering.
        "$opt" -passes='internalize,default<Oz>,lower-switch' \
            -internalize-public-api-list="$entry" linked.bc -o optimized.bc
        mv optimized.bc linked.bc
    fi
    if [ -f exception_runtime.bc ]; then
        "$link" linked.bc exception_runtime.bc -o complete.bc
        mv complete.bc linked.bc
    fi
    "$opt" -passes="$passes" \
        -internalize-public-api-list="$entry",__adapx_ada_match \
        -S linked.bc -o application.ll
    if [ "$profile" = adapx-tasking ]; then
        set -- --shared-statics "--tasks=$task_count"
    else
        set --
    fi
    "$compiler" "--entry=$entry" "$@" application.ll -o "$output"
)
