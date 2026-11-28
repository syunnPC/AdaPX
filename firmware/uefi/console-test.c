/* SPDX-License-Identifier: Apache-2.0 */

#include <Uefi.h>
#include <Protocol/SerialIo.h>

extern volatile UINT8 __adapx_serial_tx_flag, __adapx_serial_tx;
extern UINT32 adapx_read_process_clock(void);

static EFI_STATUS echo_frame(EFI_BOOT_SERVICES *boot, EFI_HANDLE image) {
  EFI_SERIAL_IO_PROTOCOL *serial;
  EFI_HANDLE *ports;
  UINTN count;
  EFI_STATUS status = boot->LocateHandleBuffer(
      ByProtocol, &gEfiSerialIoProtocolGuid, NULL, &count, &ports);
  if (EFI_ERROR(status) || !count)
    return EFI_DEVICE_ERROR;
  EFI_HANDLE port = ports[0];
  boot->FreePool(ports);
  status = boot->OpenProtocol(port, &gEfiSerialIoProtocolGuid, (VOID **)&serial,
                              image, NULL, EFI_OPEN_PROTOCOL_GET_PROTOCOL);
  if (EFI_ERROR(status) ||
      serial->SetAttributes(serial, 0, 0, 5000, DefaultParity, 0,
                            DefaultStopBits))
    return EFI_DEVICE_ERROR;
  UINT32 started = adapx_read_process_clock();
  if (boot->Stall(1000) || adapx_read_process_clock() - started < 100)
    return EFI_DEVICE_ERROR;

  /* The sender closes the frame after two bytes. Read must return both
   * and stop when the third byte times out. */
  UINT8 frame[3];
  UINTN length = sizeof(frame);
  started = adapx_read_process_clock();
  status = serial->Read(serial, &length, frame);
  UINT32 elapsed = adapx_read_process_clock() - started;
  if (status != EFI_TIMEOUT || length != 2 || elapsed < 500)
    return EFI_DEVICE_ERROR;
  UINT32 control;
  if (serial->GetControl(serial, &control) ||
      !(control & EFI_SERIAL_INPUT_BUFFER_EMPTY))
    return EFI_DEVICE_ERROR;
  status = serial->Write(serial, &length, frame);
  if (EFI_ERROR(status))
    return status;
  return boot->CloseProtocol(port, &gEfiSerialIoProtocolGuid, image, NULL);
}

static CHAR16 callback_order[3];
static UINTN callbacks;

static VOID EFIAPI record_callback(EFI_EVENT event, VOID *context) {
  (void)event;
  if (callbacks < 2)
    callback_order[callbacks] = *(CHAR16 *)context;
  ++callbacks;
}

static VOID EFIAPI exit_callback(EFI_EVENT event, VOID *context) {
  (void)event;
  *(BOOLEAN *)context = TRUE;
}

static EFI_STATUS exercise_events(EFI_SYSTEM_TABLE *system) {
  EFI_BOOT_SERVICES *boot = system->BootServices;
  EFI_EVENT timer, low, high;
  UINTN index;
  static CHAR16 labels[] = L"LH";
  if (boot->CreateEvent(EVT_TIMER, 0, NULL, NULL, &timer) ||
      boot->CreateEvent(EVT_NOTIFY_SIGNAL, TPL_CALLBACK, record_callback,
                        &labels[0], &low) ||
      boot->CreateEvent(EVT_NOTIFY_SIGNAL, TPL_NOTIFY, record_callback,
                        &labels[1], &high))
    return EFI_DEVICE_ERROR;

  EFI_TPL old = boot->RaiseTPL(TPL_NOTIFY);
  boot->SignalEvent(low);
  boot->SignalEvent(high);
  if (callbacks != 0)
    return EFI_DEVICE_ERROR;
  boot->RestoreTPL(old);
  if (callbacks != 2 || callback_order[0] != 'H' || callback_order[1] != 'L' ||
      boot->CloseEvent(low) || boot->CloseEvent(high))
    return EFI_DEVICE_ERROR;

  UINT32 start = adapx_read_process_clock();
  if (boot->SetTimer(timer, TimerRelative, 400000) ||
      boot->WaitForEvent(1, &timer, &index) ||
      adapx_read_process_clock() - start < 4000 || boot->CloseEvent(timer))
    return EFI_DEVICE_ERROR;

  EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL *output = system->ConOut;
  if (output->OutputString(output, L"Events: ") ||
      output->OutputString(output, callback_order) ||
      output->OutputString(output, L"\r\n"))
    return EFI_DEVICE_ERROR;
  return EFI_SUCCESS;
}

static EFI_STATUS loader_handoff(EFI_HANDLE image, EFI_SYSTEM_TABLE *system) {
  EFI_BOOT_SERVICES *boot = system->BootServices;
  EFI_EVENT exit_event;
  BOOLEAN exit_notified = FALSE;
  if (boot->CreateEvent(EVT_SIGNAL_EXIT_BOOT_SERVICES, TPL_NOTIFY,
                        exit_callback, &exit_notified, &exit_event))
    return EFI_DEVICE_ERROR;
  EFI_MEMORY_DESCRIPTOR map[8];
  UINTN bytes = sizeof(map), key, stride;
  UINT32 version;
  if (boot->GetMemoryMap(&bytes, map, &key, &stride, &version) ||
      stride < sizeof(*map))
    return EFI_LOAD_ERROR;

  EFI_PHYSICAL_ADDRESS address = 0, last = 0;
  for (UINTN at = 0; at < bytes; at += stride) {
    EFI_MEMORY_DESCRIPTOR *region = (VOID *)((UINT8 *)map + at);
    if (region->Type == EfiConventionalMemory && region->NumberOfPages >= 2) {
      address = region->PhysicalStart;
      last = address + EFI_PAGE_SIZE * region->NumberOfPages - 1;
      break;
    }
  }
  if (!last ||
      boot->AllocatePages(AllocateAddress, EfiLoaderData, 1, &address) ||
      boot->AllocatePages(AllocateMaxAddress, EfiLoaderData, 1, &last) ||
      last == address || boot->FreePages(last, 1))
    return EFI_OUT_OF_RESOURCES;
  volatile UINT8 *payload = (volatile UINT8 *)(UINTN)address;
  *payload = 42;

  if (boot->ExitBootServices(image, key) != EFI_INVALID_PARAMETER)
    return EFI_LOAD_ERROR;
  bytes = sizeof(map);
  if (boot->GetMemoryMap(&bytes, map, &key, &stride, &version))
    return EFI_LOAD_ERROR;
  BOOLEAN mapped = FALSE;
  for (UINTN at = 0; at < bytes; at += stride) {
    EFI_MEMORY_DESCRIPTOR *region = (VOID *)((UINT8 *)map + at);
    if (region->Type == EfiLoaderData && address >= region->PhysicalStart &&
        (address - region->PhysicalStart) / EFI_PAGE_SIZE <
            region->NumberOfPages)
      mapped = TRUE;
  }
  if (!mapped || boot->ExitBootServices(image, key))
    return EFI_LOAD_ERROR;
  if (!exit_notified || *payload != 42)
    return EFI_LOAD_ERROR;

  /* The loader owns its memory and the machine console after the handoff. */
  for (const char *c = "Loader owns memory\r\n"; *c; ++c) {
    while (__adapx_serial_tx_flag)
      ;
    __adapx_serial_tx = (UINT8)*c;
    __adapx_serial_tx_flag = 1;
  }
  return EFI_SUCCESS;
}

EFI_STATUS EFIAPI UefiMain(EFI_HANDLE image, EFI_SYSTEM_TABLE *system) {
  EFI_BOOT_SERVICES *boot = system->BootServices;
  EFI_SIMPLE_TEXT_INPUT_PROTOCOL *input = 0;
  EFI_SIMPLE_TEXT_OUTPUT_PROTOCOL *output = 0;
  EFI_INPUT_KEY key;
  UINTN index;
  if (!image || system->Hdr.Signature != EFI_SYSTEM_TABLE_SIGNATURE ||
      boot->Hdr.Signature != EFI_BOOT_SERVICES_SIGNATURE)
    return EFI_LOAD_ERROR;
  if (boot->LocateProtocol(&gEfiSimpleTextInProtocolGuid, 0, (VOID **)&input) ||
      boot->HandleProtocol(system->ConsoleOutHandle,
                           &gEfiSimpleTextOutProtocolGuid, (VOID **)&output))
    return EFI_DEVICE_ERROR;
  if (exercise_events(system))
    return EFI_DEVICE_ERROR;
  EFI_EVENT trailing_timer;
  if (boot->CreateEvent(EVT_TIMER, 0, NULL, NULL, &trailing_timer) ||
      boot->SetTimer(trailing_timer, TimerRelative, 1000000))
    return EFI_DEVICE_ERROR;
  EFI_EVENT key_or_timer[] = {trailing_timer, input->WaitForKey};
  if (boot->WaitForEvent(2, key_or_timer, &index) || index != 1 ||
      boot->CloseEvent(trailing_timer) || input->ReadKeyStroke(input, &key))
    return EFI_DEVICE_ERROR;
  if (key.ScanCode != SCAN_DOWN || key.UnicodeChar ||
      output->OutputString(output, L"Down selected\r\n"))
    return EFI_DEVICE_ERROR;
  if (echo_frame(boot, image))
    return EFI_DEVICE_ERROR;
  return loader_handoff(image, system);
}
