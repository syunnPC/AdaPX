// SPDX-License-Identifier: Apache-2.0

const REQUEST: u8 = 1;
const PASS: u8 = 2;
const ECHO: u8 = 4;

#[derive(Clone, Copy, Default)]
pub(super) enum Packet {
    #[default]
    Idle,
    Address {
        specification: u8,
        low: u8,
    },
    Data {
        address: usize,
        bytes: usize,
        writing: bool,
        interconnect: bool,
        rmw: bool,
    },
}

#[derive(Default)]
pub(super) struct LinkDiagnostics {
    control: u8,
    staging: [u8; 2],
    echo: [u8; 2],
    loopback: [u8; 2],
    data_ready: bool,
    packet_error: bool,
    memory: [u8; 10],
    transferred: usize,
    pub(super) packet: Packet,
}

impl LinkDiagnostics {
    pub(super) fn control(&self) -> u8 {
        self.control
    }

    pub(super) fn select(&mut self, command: u8) {
        if (command ^ self.control) & (PASS | ECHO) != 0 {
            self.packet = Packet::Idle;
            self.data_ready = false;
            self.packet_error = false;
        }
        self.control = command & (REQUEST | PASS | ECHO);
    }

    pub(super) fn bypasses_ip(&self) -> bool {
        self.control & PASS != 0
    }

    pub(super) fn turnaround(&self, loopback: bool) -> bool {
        self.control & ECHO != 0 || loopback
    }

    fn buffer(&mut self, loopback: bool) -> &mut [u8; 2] {
        if self.control & ECHO != 0 {
            &mut self.echo
        } else {
            debug_assert!(loopback);
            &mut self.loopback
        }
    }

    pub(super) fn requested(&self) -> bool {
        self.control & REQUEST != 0
    }

    pub(super) fn stage_raw_byte(&mut self, byte: usize, value: u8) -> [u8; 2] {
        self.staging[byte] = value;
        self.staging
    }

    pub(super) fn set_packet_error(&mut self) {
        self.packet = Packet::Idle;
        self.packet_error = true;
    }

    pub(super) fn set_packet_address(&mut self, low: u8, specification: u8) {
        if self.requested() {
            self.packet_error = false;
            self.packet = Packet::Address { specification, low };
        }
    }

    pub(super) fn snapshot_memory(&mut self, bytes: &[u8]) {
        self.transferred = 0;
        self.memory[..bytes.len()].copy_from_slice(bytes);
    }

    pub(super) fn read_memory(&self, byte: usize) -> u8 {
        self.memory[self.transferred + byte]
    }

    pub(super) fn stage_memory(&mut self, bytes: &[u8]) -> (&[u8], usize) {
        let end = self.transferred + bytes.len();
        self.memory[self.transferred..end].copy_from_slice(bytes);
        (&self.memory[..end], self.transferred)
    }

    pub(super) fn advance_packet(
        &mut self,
        address: usize,
        bytes: usize,
        writing: bool,
        interconnect: bool,
        rmw: bool,
    ) {
        self.transferred += bytes.min(2);
        self.packet = if bytes > 2 {
            Packet::Data {
                address: address + 2,
                bytes: bytes - 2,
                writing,
                interconnect,
                rmw,
            }
        } else {
            Packet::Idle
        };
    }

    pub(super) fn status(&self, reset: bool) -> u8 {
        // Upper 8255 Port B, drawing 172322 sheet 4. Alarm and CPU fatal
        // are inactive; read parity error and IPC condition are unmodeled.
        let ready = self.data_ready || matches!(self.packet, Packet::Data { writing: false, .. });
        u8::from(!ready) << 7      // DATA.RDY-
            | 1 << 6              // CP.ALARM-
            | u8::from(!reset) << 5 // PLKRESET-
            | u8::from(self.requested()) << 4
            | 1 << 2              // FATAL.CP.-
            | u8::from(!self.packet_error) << 1 // BUS.ERR.-
    }

    pub(super) fn write_port(
        &mut self,
        byte: usize,
        value: u8,
        loopback: bool,
    ) -> Result<(), String> {
        self.check_pass(loopback)?;
        self.staging[byte] = value;
        if byte == 1 && self.control & REQUEST != 0 {
            *self.buffer(loopback) = self.staging;
            self.data_ready = true;
        }
        Ok(())
    }

    pub(super) fn read_port(&mut self, byte: usize, loopback: bool) -> Result<u8, String> {
        self.check_pass(loopback)?;
        let value = self.buffer(loopback)[byte];
        if byte == 1 {
            self.data_ready = false;
        }
        Ok(value)
    }

    fn check_pass(&self, loopback: bool) -> Result<(), String> {
        if !self.bypasses_ip() {
            Err("ProcLink data ports require PASS mode".into())
        } else if !self.turnaround(loopback) {
            Err("ProcLink command transfers require a selected turnaround in PASS mode".into())
        } else {
            Ok(())
        }
    }

    pub(super) fn read_window(&mut self, byte: usize, loopback: bool) -> u8 {
        self.buffer(loopback)[byte % 2]
    }

    pub(super) fn write_window(&mut self, byte: usize, value: u8, loopback: bool) {
        self.buffer(loopback)[byte % 2] = value;
        self.data_ready = true;
    }
}
