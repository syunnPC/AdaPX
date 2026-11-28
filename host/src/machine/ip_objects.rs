// SPDX-License-Identifier: Apache-2.0

const DIRECTORY: usize = 8;
const OBJECT_BYTES: usize = 16;
const SYSTEM_KIND: u8 = 0x1f;
const PROCESSOR_CLASS: u8 = 0x60;
const IP_CLASS: u8 = 0x40;
const READ: u32 = 1 << 18;
const WRITE: u32 = 1 << 19;
const COORDINATES: u32 = 0xfff0_fff0;

#[derive(Clone, Copy)]
pub(super) struct Object {
    pub(super) descriptor: usize,
    pub(super) fence: usize,
    pub(super) data_length: usize,
    access_length: usize,
    kind: u8,
}

impl Object {
    fn is_type(self, kind: u8) -> bool {
        self.kind & SYSTEM_KIND == kind
    }

    fn is_ip_type(self, kind: u8) -> bool {
        self.is_type(kind) && matches!(self.kind & PROCESSOR_CLASS, 0 | IP_CLASS)
    }

    pub(super) fn slot(self, index: usize) -> Option<usize> {
        let offset = (index + 1) * 4;
        (offset <= self.access_length).then(|| self.fence - offset)
    }
}

pub(super) struct ExtendedType {
    pub(super) definition: u32,
    pub(super) representation: u32,
    pub(super) private: bool,
}

pub(super) struct Processor {
    pub(super) object: Object,
    pub(super) data: Object,
    pub(super) control: Object,
    pub(super) mailbox: Object,
}

pub(super) struct Objects<'a>(pub(super) &'a [u8]);

impl Objects<'_> {
    fn word(&self, pos: usize) -> usize {
        usize::from(u16::from_le_bytes([self.0[pos], self.0[pos + 1]]))
    }

    fn dword(&self, pos: usize) -> u32 {
        u32::from_le_bytes(self.0[pos..pos + 4].try_into().expect("descriptor field"))
    }

    fn descriptor_slot(&self, table: Object, index: usize) -> Option<usize> {
        let offset = index * OBJECT_BYTES;
        (offset + OBJECT_BYTES <= table.data_length).then_some(table.fence + offset)
    }

    fn directory(&self) -> Option<Object> {
        let object = self.storage(DIRECTORY + OBJECT_BYTES * 2)?;
        (object.fence == DIRECTORY && object.is_type(1) && object.data_length >= 48)
            .then_some(object)
    }

    fn descriptor(&self, ad: u32) -> Option<usize> {
        if ad & 1 == 0 {
            return None;
        }
        let directory = self.directory()?;
        let table = self.storage(self.descriptor_slot(directory, (ad >> 20) as usize)?)?;
        if !table.is_type(1) {
            return None;
        }
        self.descriptor_slot(table, ((ad >> 4) & 0xfff) as usize)
    }

    fn storage(&self, descriptor: usize) -> Option<Object> {
        let bytes = self.0.get(descriptor..descriptor + OBJECT_BYTES)?;
        if bytes[0] & 0x17 != 0x17 || bytes[8] & 0x80 != 0 {
            return None;
        }
        let fence = (self.dword(descriptor) >> 8) as usize;
        let access_length = (self.word(descriptor + 6) + 1) & !3;
        let data_length = if bytes[0] & 8 != 0 {
            self.word(descriptor + 4) + 1
        } else {
            0
        };
        (access_length <= fence && fence + data_length <= self.0.len()).then_some(Object {
            descriptor,
            fence,
            data_length,
            access_length,
            kind: bytes[8],
        })
    }

    fn underlying(&self, descriptor: usize) -> Option<Object> {
        let ad = self.dword(descriptor) & COORDINATES | 1;
        self.storage(self.descriptor(ad)?)
    }

    fn access(&self, ad: u32) -> Option<Object> {
        let descriptor = self.descriptor(ad)?;
        if self.0[descriptor] & 7 != 6 {
            return self.storage(descriptor);
        }
        let storage = self.underlying(descriptor)?;
        let offset = self.word(descriptor + 12);
        let access_length = self.word(descriptor + 14) + 1;
        if access_length < 4 || offset + access_length > storage.access_length {
            return None;
        }
        Some(Object {
            fence: storage.fence - offset,
            access_length,
            kind: self.0[descriptor + 8],
            ..storage
        })
    }

    pub(super) fn data(&self, ad: u32) -> Option<Object> {
        let descriptor = self.descriptor(ad)?;
        let object = if self.0[descriptor] & 15 == 14 {
            let storage = self.underlying(descriptor)?;
            let offset = self.word(descriptor + 6);
            let data_length = self.word(descriptor + 4) + 1;
            if offset + data_length > storage.data_length {
                return None;
            }
            Object {
                fence: storage.fence + offset,
                data_length,
                kind: self.0[descriptor + 8],
                ..storage
            }
        } else {
            self.storage(descriptor)?
        };
        (object.data_length > 0 && matches!(object.kind & PROCESSOR_CLASS, 0 | IP_CLASS))
            .then_some(object)
    }

    pub(super) fn interconnect(&self, ad: u32) -> Option<Object> {
        let descriptor = self.descriptor(ad)?;
        if self.0[descriptor] & 0x1f != 0x0c {
            return None;
        }
        Some(Object {
            descriptor,
            fence: (self.dword(descriptor) >> 8) as usize,
            data_length: self.word(descriptor + 4) + 1,
            access_length: 0,
            kind: 0,
        })
    }

    fn ad(&self, object: Object, index: usize) -> Option<u32> {
        Some(self.dword(object.slot(index)?))
    }

    pub(super) fn processor(&self, id: usize) -> Option<Processor> {
        let directory = self.directory()?;
        let table = self.storage(self.descriptor_slot(directory, 1)?)?;
        if !table.is_type(1) {
            return None;
        }
        let object = self.storage(self.descriptor_slot(table, id)?)?;
        if !object.is_ip_type(6) {
            return None;
        }
        let data = self.data(self.ad(object, 0)?)?;
        let control = self.data(self.ad(object, 6)?)?;
        let mailbox = self.data(self.ad(object, 2)?)?;
        (data.data_length >= 8
            && control.data_length >= 0x9a
            && control.fence == data.fence + 8
            && control.fence + control.data_length <= data.fence + data.data_length
            && mailbox.is_type(16)
            && mailbox.data_length >= 10)
            .then_some(Processor {
                object,
                data,
                control,
                mailbox,
            })
    }

    pub(super) fn communication_mailbox(&self, ad: u32, broadcast: bool) -> Option<Object> {
        let processor = self.access(ad)?;
        if !processor.is_type(6) {
            return None;
        }
        let slot = if processor.kind & PROCESSOR_CLASS == IP_CLASS {
            2
        } else {
            1
        };
        let mailbox = self.data(self.ad(processor, slot + usize::from(broadcast))?)?;
        (mailbox.is_type(16) && mailbox.data_length >= 10).then_some(mailbox)
    }

    pub(super) fn global_mailbox(&self, processor: Object) -> Option<Object> {
        let mailbox = self.data(self.ad(processor, 3)?)?;
        (mailbox.is_type(16) && mailbox.data_length >= 10).then_some(mailbox)
    }

    pub(super) fn dispatch_objects(&self, processor: Object) -> Option<(u32, u32)> {
        Some((self.ad(processor, 12)?, self.ad(processor, 5)?))
    }

    pub(super) fn same_processor(&self, ad: u32, processor: Object) -> bool {
        self.access(ad)
            .is_some_and(|object| object.descriptor == processor.descriptor)
    }

    pub(super) fn process_environment(
        &self,
        processor: Object,
        selector: u16,
    ) -> Option<(Object, Object)> {
        if selector == 0 || selector & 3 != 0 {
            return None;
        }
        let index = 20 + usize::from(selector / 4);
        let process = self.access(self.ad(processor, index)?)?;
        if !process.is_ip_type(5) {
            return None;
        }
        let data = self.data(self.ad(process, 0)?)?;
        if data.data_length < 188
            || self.word(data.fence) & 3 != 0
            || self.word(data.fence + 2) & 0x0c != 8
        {
            return None;
        }
        let context = self.access(self.ad(process, 1)?)?;
        context.is_ip_type(4).then_some((process, context))
    }

    pub(super) fn process_context(&self, processor: Object, selector: u16) -> Option<Object> {
        self.process_environment(processor, selector)
            .map(|(_, context)| context)
    }

    pub(super) fn carrier(&self, ad: u32) -> Option<Object> {
        let object = self.data(ad)?;
        (object.is_type(8) && object.data_length >= 12 && object.slot(8).is_some())
            .then_some(object)
    }

    pub(super) fn globals(&self, process: Object) -> Option<u32> {
        self.ad(process, 2)
    }

    pub(super) fn accessible_segment(&self, ad: u32) -> bool {
        Self::permits(ad, true, false)
            && self
                .access(ad)
                .is_some_and(|segment| segment.slot(0).is_some())
    }

    pub(super) fn type_control(&self, ad: u32) -> Option<(u32, u32)> {
        let object = self.data(ad)?;
        if !object.is_type(14) || object.data_length < 4 {
            return None;
        }
        Some((self.dword(object.fence), self.ad(object, 0)?))
    }

    pub(super) fn extended_type(&self, ad: u32) -> Option<ExtendedType> {
        // The DEBUG-432 Type Descriptor template exposes the Release 2 layout.
        let descriptor = self.descriptor(ad)?;
        let flags = self.0[descriptor];
        if flags & 7 != 5 {
            return None;
        }
        let definition = self.dword(descriptor + 4);
        let definition_entry = self.descriptor(definition)?;
        let definition_flags = self.0[definition_entry];
        let definition_kind = self.0[definition_entry + 8] & SYSTEM_KIND;
        if definition_flags & 0x17 != 0x17
            || !(definition_kind == 13 || definition_kind == 10 && definition_flags & 8 != 0)
        {
            return None;
        }
        let representation = self.dword(descriptor + 12);
        if representation & 1 != 0 {
            let entry = self.descriptor(representation)?;
            if self.0[entry] & 4 == 0 {
                return None;
            }
        }
        Some(ExtendedType {
            definition,
            representation,
            private: flags & 8 != 0,
        })
    }

    pub(super) fn defining_type(&self, ad: u32) -> Option<u32> {
        if let Some(extended) = self.extended_type(ad) {
            return Some(extended.definition);
        }
        let descriptor = self.descriptor(ad)?;
        let object = if self.0[descriptor] & 7 == 6 {
            self.underlying(descriptor)?
        } else {
            self.storage(descriptor)?
        };
        let defining = self.dword(object.descriptor + 12);
        let definition = self.access(defining)?;
        definition.is_type(13).then_some(defining)
    }

    pub(super) fn entry_image(&self, ad: u32) -> Option<[u8; OBJECT_BYTES]> {
        let address = self.descriptor(ad)?;
        self.0[address..address + OBJECT_BYTES].try_into().ok()
    }

    pub(super) fn process_carrier(&self, process: Object) -> Option<u32> {
        self.ad(process, 4)
    }

    pub(super) fn select_slot(
        &self,
        context: Object,
        selector: u16,
        writing: bool,
    ) -> Option<usize> {
        let environment = usize::from(selector & 3);
        let scope = if environment == 0 {
            context
        } else {
            let entered = self.ad(context, 4 + environment)?;
            if !Self::permits(entered, true, writing) {
                return None;
            }
            self.access(entered)?
        };
        scope.slot(usize::from(selector / 4))
    }

    pub(super) fn select(&self, context: Object, selector: u16) -> Option<u32> {
        Some(self.dword(self.select_slot(context, selector, false)?))
    }

    pub(super) fn descriptor_to_mark(&self, ad: u32) -> Option<usize> {
        self.descriptor(ad).map(|descriptor| descriptor + 9)
    }

    pub(super) fn permits(ad: u32, read: bool, write: bool) -> bool {
        (!read || ad & READ != 0) && (!write || ad & WRITE != 0)
    }
}
