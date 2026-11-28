// SPDX-License-Identifier: Apache-2.0

use std::io::{Read, Write};
use std::process::{Command, Output, Stdio};
use std::sync::mpsc;
use std::time::Duration;

mod support;

#[test]
#[ignore = "requires the GDP shared library built by GPRbuild"]
fn reset_reenters_the_ap_and_controls_gdp_memory_retention() {
    // The first GDP instruction writes a flag. On resumption the guest reads it
    // and branches directly to the breakpoint if the write survived.
    let start = "GDP 1 accepted START, IP=";
    for (kind, reset_ip, steps, serial) in [
        ("init-system", "93", "4", &b">?>"[..]),
        ("panel-reset", "93", "4", &b">?>"[..]),
        ("ac-power-fail", "149", "4", &b">?>"[..]),
        ("cold", "64", "5", &b">?>?"[..]),
        ("dc-power-fail", "64", "5", &b">?>?"[..]),
    ] {
        let output = run(&[
            "--serial-boot",
            "--reset-at",
            "1",
            "--reset-kind",
            kind,
            "--serial-out",
            "-",
            "--steps",
            steps,
            "examples/scalar-object.bin",
        ]);
        let trace = String::from_utf8(output.stderr).unwrap();
        assert!(output.status.success(), "{kind}: {trace}");
        assert_eq!(output.stdout, serial, "{kind}");
        assert_eq!(
            trace
                .lines()
                .filter_map(|line| line.strip_prefix(start))
                .collect::<Vec<_>>(),
            ["64", reset_ip],
            "{kind}: {trace}",
        );
        assert!(trace.lines().any(|line| line == "Breakpoint at IP=149"));
    }
}

fn run(arguments: &[&str]) -> Output {
    host_command()
        .args(arguments)
        .output()
        .expect("host should start")
}

fn host_command() -> Command {
    let test_exe = std::env::current_exe().expect("test executable path");
    let profile = test_exe
        .ancestors()
        .nth(2)
        .expect("Cargo profile directory");
    let mut command =
        Command::new(profile.join(format!("adapx-host{}", std::env::consts::EXE_SUFFIX)));
    command.current_dir(support::manifest_dir().join(".."));
    command
}

#[test]
#[ignore = "requires the GDP shared library built by GPRbuild"]
fn ap_retries_a_serial_boot_after_reporting_a_bad_frame() {
    let media = run(&[
        "--encode-serial-boot",
        "-",
        "--library",
        ".",
        "examples/scalar-object.bin",
    ]);
    assert!(media.status.success(), "{:?}", media.stderr);
    let mut bad_header = media.stdout[..20].to_vec();
    bad_header[6] ^= 1;

    let mut child = host_command()
        .args([
            "--ap-rom",
            "--serial-in",
            "-",
            "--serial-out",
            "-",
            "--steps",
            "8",
            "firmware/boot.rom",
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let mut input = child.stdin.take().unwrap();
    let mut output = child.stdout.take().unwrap();
    let (send, receive) = mpsc::channel();
    let read_serial = std::thread::spawn(move || {
        let mut byte = [0];
        while output.read_exact(&mut byte).is_ok() && send.send(byte[0]).is_ok() {}
    });
    let expect_serial = |expected: &[u8]| -> Result<(), String> {
        for &byte in expected {
            let actual = receive
                .recv_timeout(Duration::from_secs(10))
                .map_err(|error| format!("waiting for AP console {expected:?}: {error}"))?;
            if actual != byte {
                return Err(format!("expected AP byte {byte:#04x}, got {actual:#04x}"));
            }
        }
        Ok(())
    };
    let retry = (|| -> Result<(), String> {
        expect_serial(b">!N")?;
        input
            .write_all(&bad_header)
            .map_err(|error| error.to_string())?;
        expect_serial(b"?!L")?;
        let (sent, written) = mpsc::sync_channel(1);
        std::thread::spawn(move || {
            drop(sent.send(input.write_all(&media.stdout)));
        });
        expect_serial(b"?")?;
        written
            .recv_timeout(Duration::from_secs(10))
            .map_err(|error| format!("sending replacement image: {error}"))?
            .map_err(|error| error.to_string())
    })();
    if retry.is_err() {
        drop(child.kill());
    }
    let boot = child.wait_with_output().unwrap();
    read_serial.join().unwrap();
    let trace = String::from_utf8(boot.stderr).unwrap();
    assert!(retry.is_ok(), "{retry:?}\n{trace}");
    assert!(boot.status.success(), "{trace}");
    assert!(trace.lines().any(|line| line == "Breakpoint at IP=149"));
}

#[test]
fn help_does_not_require_a_library() {
    let output = run(&["--library", ".", "--help"]);
    assert!(output.status.success());
    let stdout = String::from_utf8(output.stdout).expect("UTF-8 help");
    assert!(stdout.starts_with("Usage: adapx-host "));
}

#[test]
fn rejects_invalid_execution_options_before_opening_input() {
    let cases: &[(&[&str], &str)] = &[
        (&["--ip", "65537"], "--ip must be between"),
        (&["--steps"], "--steps requires"),
        (&["--gdp-mhz", "6"], "--gdp-mhz requires 4, 5, 7, or 8"),
        (&["--gdp-mhz"], "--gdp-mhz requires 4, 5, 7, or 8"),
        (
            &["--disassemble", "--gdp-mhz", "4"],
            "--gdp-mhz requires GDP execution",
        ),
    ];
    for &(options, expected) in cases {
        let mut args = vec!["input.bin"];
        args.extend_from_slice(options);
        let output = run(&args);
        let stderr = String::from_utf8_lossy(&output.stderr);
        assert!(!output.status.success(), "{options:?}");
        assert!(stderr.starts_with(expected), "{options:?}: {stderr}");
    }
}

#[test]
#[ignore = "requires the GDP shared library built by GPRbuild"]
fn conditional_branch_reaches_breakpoint() {
    let output = run(&["--gdp-mhz", "4", "--steps", "4", "examples/branch.bin"]);

    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(String::from_utf8_lossy(&output.stdout)
        .lines()
        .any(|line| line == "Breakpoint at IP=49"));
}

#[test]
#[ignore = "requires the GDP shared library built by GPRbuild"]
fn boots_an_instruction_object_through_the_ap() {
    let output = run(&[
        "--machine",
        "--gdp-mhz",
        "8",
        "--steps",
        "4",
        "examples/branch-object.bin",
    ]);
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let trace = String::from_utf8(output.stdout).unwrap();
    assert!(trace.lines().any(|line| line == "AP console: >"));
    assert!(trace
        .lines()
        .any(|line| line == "GDP 1 accepted START, IP=64"));
    assert!(trace.lines().any(|line| line == "Breakpoint at IP=113"));
}

#[test]
#[ignore = "requires the GDP shared library built by GPRbuild"]
fn disassembles_sequentially_across_a_branch() {
    let out = run(&["--disassemble", "--steps", "5", "examples/branch.bin"]);
    assert!(
        out.status.success(),
        "{}",
        String::from_utf8_lossy(&out.stderr)
    );
    let text = String::from_utf8(out.stdout).unwrap();
    let instructions: Vec<_> = text
        .lines()
        .map(|line| {
            let mut fields = line.split_whitespace();
            (fields.next().unwrap(), fields.next().unwrap())
        })
        .collect();
    assert_eq!(
        instructions,
        [
            ("0", "ONE_O"),
            ("10", "EQZ_O"),
            ("22", "BR_F"),
            ("39", "ONE_O"),
            ("49", "BREAKPOINT"),
        ]
    );
}

#[test]
#[ignore = "requires the GDP shared library built by GPRbuild"]
fn empty_boot_rom_reports_failure_before_starting_the_gdp() {
    let output = run(&["--ap-rom", "firmware/boot.rom"]);
    assert!(!output.status.success());
    assert!(String::from_utf8_lossy(&output.stdout).contains("AP console: >!"));
    assert!(String::from_utf8_lossy(&output.stderr).contains("without sending START"));
}

#[test]
#[ignore = "requires the GDP shared library built by GPRbuild"]
fn delayed_process_resumes_and_reads_its_clock() {
    let out = run(&["--machine", "--steps", "8", "examples/dispatch-object.bin"]);
    assert!(
        out.status.success(),
        "{}",
        String::from_utf8_lossy(&out.stderr)
    );
    assert!(String::from_utf8_lossy(&out.stdout)
        .lines()
        .any(|line| line == "Breakpoint at IP=138"));
}
