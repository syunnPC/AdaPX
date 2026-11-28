// SPDX-License-Identifier: Apache-2.0

use std::path::PathBuf;

pub fn manifest_dir() -> PathBuf {
    if let Some(dir) = std::env::var_os("CARGO_MANIFEST_DIR") {
        return dir.into();
    }

    std::env::current_exe()
        .expect("test executable path")
        .ancestors()
        .find(|dir| dir.join("Cargo.toml").is_file())
        .expect("Cargo manifest directory")
        .to_path_buf()
}
