// SPDX-License-Identifier: Apache-2.0

use crate::machine::Machine;
use same_file::Handle;
use std::fs::File;
use std::io::{self, Read, Write};
use std::path::Path;
use std::sync::mpsc::{self, Receiver, TryRecvError};

#[derive(Default)]
enum Input {
    #[default]
    Closed,
    File(File),
    Stdin(Receiver<io::Result<Vec<u8>>>),
}

impl Input {
    fn open(path: &Path) -> io::Result<Self> {
        if path != Path::new("-") {
            return File::open(path).map(Self::File);
        }
        let (sender, receiver) = mpsc::sync_channel(1);
        std::thread::Builder::new()
            .name("serial-input".into())
            .spawn(move || {
                let mut stdin = io::stdin().lock();
                let mut buffer = [0; 1024];
                loop {
                    match stdin.read(&mut buffer) {
                        Ok(0) => break,
                        Ok(size) => {
                            if sender.send(Ok(buffer[..size].to_vec())).is_err() {
                                break;
                            }
                        }
                        Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                        Err(error) => {
                            let _result = sender.send(Err(error));
                            break;
                        }
                    }
                }
            })?;
        Ok(Self::Stdin(receiver))
    }

    fn read(&mut self, machine: &mut Machine, wait: bool) -> io::Result<()> {
        match self {
            Self::Closed => {}
            Self::File(file) => {
                let mut buffer = [0; 1024];
                let size = file.read(&mut buffer)?;
                if size == 0 {
                    *self = Self::Closed;
                } else {
                    machine.queue_input(&buffer[..size]);
                }
            }
            Self::Stdin(receiver) => {
                let packet = if wait {
                    receiver.recv().map_err(|_| TryRecvError::Disconnected)
                } else {
                    receiver.try_recv()
                };
                match packet {
                    Ok(bytes) => machine.queue_input(&bytes?),
                    Err(TryRecvError::Empty) => {}
                    Err(TryRecvError::Disconnected) => *self = Self::Closed,
                }
            }
        }
        Ok(())
    }
}

#[derive(Default)]
pub struct Serial {
    input: Input,
    output: Option<Box<dyn Write>>,
}

impl Serial {
    pub fn open(input: Option<&Path>, output: Option<&Path>, program: &File) -> io::Result<Self> {
        let input = input.map(Input::open).transpose()?.unwrap_or_default();
        let output: Option<Box<dyn Write>> = match output {
            Some(path) if path != Path::new("-") => {
                let file = File::options()
                    .write(true)
                    .create(true)
                    .truncate(false)
                    .open(path)?;
                if file.metadata()?.is_file() {
                    let target = Handle::from_file(file.try_clone()?)?;
                    let source = match &input {
                        Input::File(file) => Some(Handle::from_file(file.try_clone()?)?),
                        Input::Stdin(_) => Handle::stdin().ok(),
                        Input::Closed => None,
                    };
                    if target == Handle::from_file(program.try_clone()?)?
                        || source.as_ref() == Some(&target)
                    {
                        return Err(io::Error::new(
                            io::ErrorKind::InvalidInput,
                            "serial output would overwrite an input file",
                        ));
                    }
                    file.set_len(0)?;
                }
                Some(Box::new(file))
            }
            Some(_) => Some(Box::new(io::stdout())),
            None => None,
        };
        Ok(Self { input, output })
    }

    pub fn exchange(&mut self, machine: &mut Machine) -> Result<(), String> {
        self.exchange_input(machine, false)?;
        self.flush(machine)
    }

    pub(crate) fn boot_exchange(&mut self, machine: &mut Machine) -> Result<(), String> {
        self.flush(machine)?;
        self.exchange_input(machine, machine.waiting_for_serial())
    }

    pub(crate) fn has_input(&self) -> bool {
        !matches!(self.input, Input::Closed)
    }

    fn exchange_input(&mut self, machine: &mut Machine, wait: bool) -> Result<(), String> {
        if !machine.input_pending() {
            self.input
                .read(machine, wait)
                .map_err(|error| format!("serial input: {error}"))?;
        }
        Ok(())
    }

    fn flush(&mut self, machine: &mut Machine) -> Result<(), String> {
        if let Some(output) = &mut self.output {
            Self::write_console(machine, output)?;
        }
        Ok(())
    }

    pub(crate) fn flush_running(&mut self, machine: &mut Machine) -> Result<(), String> {
        if !machine.console_output().is_empty() {
            match &mut self.output {
                Some(output) => Self::write_console(machine, output)?,
                None => Self::write_console(machine, &mut io::stdout().lock())?,
            }
        }
        Ok(())
    }

    fn write_console(machine: &mut Machine, output: &mut dyn Write) -> Result<(), String> {
        if !machine.console_output().is_empty() {
            output
                .write_all(machine.console_output())
                .and_then(|()| output.flush())
                .map_err(|error| format!("serial output: {error}"))?;
            machine.clear_output();
        }
        Ok(())
    }
}
