"""Built-in Linux ATA pass-through for SMART status and security erase."""

from __future__ import annotations

import ctypes
import fcntl
import os
from collections.abc import Callable
from dataclasses import dataclass

SG_IO = 0x2285
SG_DXFER_NONE = -1
SG_DXFER_TO_DEV = -2
SG_DXFER_FROM_DEV = -3
ATA_PASS_THROUGH_16 = 0x85
ATA_IDENTIFY_DEVICE = 0xEC
ATA_SMART = 0xB0
ATA_SMART_RETURN_STATUS = 0xDA
ATA_SECURITY_SET_PASSWORD = 0xF1
ATA_SECURITY_UNLOCK = 0xF2
ATA_SECURITY_ERASE_PREPARE = 0xF3
ATA_SECURITY_ERASE_UNIT = 0xF4
ATA_SECURITY_DISABLE_PASSWORD = 0xF6
TOOL_PASSWORD = b"ToolboxDiskErase"
MAX_TIMEOUT_SECONDS = 12 * 60 * 60


class AtaError(RuntimeError):
    pass


class _SgIoHeader(ctypes.Structure):
    _fields_ = [
        ("interface_id", ctypes.c_int),
        ("dxfer_direction", ctypes.c_int),
        ("cmd_len", ctypes.c_ubyte),
        ("mx_sb_len", ctypes.c_ubyte),
        ("iovec_count", ctypes.c_ushort),
        ("dxfer_len", ctypes.c_uint),
        ("dxferp", ctypes.c_void_p),
        ("cmdp", ctypes.POINTER(ctypes.c_ubyte)),
        ("sbp", ctypes.POINTER(ctypes.c_ubyte)),
        ("timeout", ctypes.c_uint),
        ("flags", ctypes.c_uint),
        ("pack_id", ctypes.c_int),
        ("usr_ptr", ctypes.c_void_p),
        ("status", ctypes.c_ubyte),
        ("masked_status", ctypes.c_ubyte),
        ("msg_status", ctypes.c_ubyte),
        ("sb_len_wr", ctypes.c_ubyte),
        ("host_status", ctypes.c_ushort),
        ("driver_status", ctypes.c_ushort),
        ("resid", ctypes.c_int),
        ("duration", ctypes.c_uint),
        ("info", ctypes.c_uint),
    ]


@dataclass(frozen=True)
class AtaRegisters:
    status: int
    error: int
    lba_mid: int
    lba_high: int


@dataclass(frozen=True)
class AtaIdentity:
    model: str
    serial: str
    security: int
    smart_supported: bool
    smart_enabled: bool
    enhanced_erase_minutes: int | None

    @property
    def security_supported(self) -> bool:
        return bool(self.security & 0x01)

    @property
    def security_enabled(self) -> bool:
        return bool(self.security & 0x02)

    @property
    def security_locked(self) -> bool:
        return bool(self.security & 0x04)

    @property
    def security_frozen(self) -> bool:
        return bool(self.security & 0x08)

    @property
    def enhanced_erase_supported(self) -> bool:
        return bool(self.security & 0x20)


def _words(data: bytes) -> list[int]:
    if len(data) != 512:
        raise AtaError(f"ATA IDENTIFY returned {len(data)} bytes instead of 512")
    return [data[offset] | data[offset + 1] << 8 for offset in range(0, 512, 2)]


def _identify_text(words: list[int], start: int, end: int) -> str:
    value = bytearray()
    for word in words[start:end]:
        value.extend((word >> 8, word & 0xFF))
    return value.decode("ascii", errors="replace").strip()


def parse_identify(data: bytes) -> AtaIdentity:
    words = _words(data)
    model = _identify_text(words, 27, 47)
    serial = _identify_text(words, 10, 20)
    if words[0] in (0, 0xFFFF) or not model or any(
        not 32 <= ord(character) <= 126 for character in model + serial
    ):
        raise AtaError("ATA IDENTIFY returned invalid device data")
    estimate = words[90]
    return AtaIdentity(
        model=model,
        serial=serial,
        security=words[128],
        smart_supported=bool(words[82] & 0x01),
        smart_enabled=bool(words[85] & 0x01),
        enhanced_erase_minutes=estimate if estimate not in (0, 0xFFFF) else None,
    )


def _ata_cdb(
    command: int,
    *,
    protocol: int,
    feature: int = 0,
    lba_mid: int = 0,
    lba_high: int = 0,
    transfer: str | None = None,
    ck_cond: bool = False,
) -> bytes:
    cdb = bytearray(16)
    cdb[0] = ATA_PASS_THROUGH_16
    cdb[1] = protocol << 1
    cdb[2] = 0x20 if ck_cond else 0
    cdb[4] = feature
    cdb[10] = lba_mid
    cdb[12] = lba_high
    cdb[14] = command
    if transfer is not None:
        cdb[6] = 1
        cdb[2] |= 0x06
        if transfer == "in":
            cdb[2] |= 0x08
        elif transfer != "out":
            raise ValueError(f"unsupported ATA transfer direction: {transfer}")
    return bytes(cdb)


def _ata_registers(sense: bytes) -> AtaRegisters | None:
    if len(sense) < 8 or sense[0] not in (0x72, 0x73):
        return None
    end = min(len(sense), 8 + sense[7])
    offset = 8
    while offset + 2 <= end:
        length = sense[offset + 1]
        descriptor_end = offset + 2 + length
        if descriptor_end > end:
            return None
        if sense[offset] == 0x09 and length >= 0x0C:
            return AtaRegisters(
                status=sense[offset + 13],
                error=sense[offset + 3],
                lba_mid=sense[offset + 9],
                lba_high=sense[offset + 11],
            )
        offset = descriptor_end
    return None


def _issue(
    descriptor: int,
    cdb: bytes,
    *,
    direction: int = SG_DXFER_NONE,
    data: bytes = b"",
    timeout_seconds: int = 15,
    allow_ata_error: bool = False,
) -> tuple[bytes, AtaRegisters | None]:
    command = (ctypes.c_ubyte * len(cdb)).from_buffer_copy(cdb)
    sense = (ctypes.c_ubyte * 64)()
    transfer = ctypes.create_string_buffer(data, len(data)) if data else None
    header = _SgIoHeader(
        interface_id=ord("S"),
        dxfer_direction=direction,
        cmd_len=len(cdb),
        mx_sb_len=len(sense),
        iovec_count=0,
        dxfer_len=len(data),
        dxferp=ctypes.cast(transfer, ctypes.c_void_p) if transfer is not None else None,
        cmdp=ctypes.cast(command, ctypes.POINTER(ctypes.c_ubyte)),
        sbp=ctypes.cast(sense, ctypes.POINTER(ctypes.c_ubyte)),
        timeout=timeout_seconds * 1000,
        flags=0,
        pack_id=0,
        usr_ptr=None,
        status=0,
        masked_status=0,
        msg_status=0,
        sb_len_wr=0,
        host_status=0,
        driver_status=0,
        resid=0,
        duration=0,
        info=0,
    )
    raw_header = bytearray(ctypes.string_at(ctypes.byref(header), ctypes.sizeof(header)))
    try:
        fcntl.ioctl(descriptor, SG_IO, raw_header, True)
    except OSError as exc:
        raise AtaError(f"ATA pass-through failed: {exc.strerror or exc}") from exc
    ctypes.memmove(ctypes.byref(header), bytes(raw_header), ctypes.sizeof(header))
    if header.host_status != 0 or header.driver_status not in (0, 0x08):
        raise AtaError(f"ATA pass-through transport failed (host={header.host_status}, driver={header.driver_status})")
    returned_sense = bytes(sense[: header.sb_len_wr])
    registers = _ata_registers(returned_sense)
    if header.status not in (0, 0x02):
        raise AtaError(f"ATA pass-through returned SCSI status {header.status:#x}")
    if header.status == 0x02 and registers is None:
        raise AtaError("ATA pass-through returned CHECK CONDITION without ATA status")
    if registers is not None and registers.status & 0x01 and not allow_ata_error:
        raise AtaError(f"ATA command failed (error register {registers.error:#x})")
    return (ctypes.string_at(transfer, len(data)) if transfer is not None else b""), registers


def identify(descriptor: int) -> AtaIdentity:
    for attempt in range(2):
        data, _registers = _issue(
            descriptor,
            _ata_cdb(ATA_IDENTIFY_DEVICE, protocol=4, transfer="in"),
            direction=SG_DXFER_FROM_DEV,
            data=bytes(512),
        )
        try:
            return parse_identify(data)
        except AtaError:
            if attempt:
                raise
    raise AtaError("ATA IDENTIFY returned invalid device data")


def smart_status(descriptor: int) -> str:
    identity = identify(descriptor)
    if not identity.smart_supported or not identity.smart_enabled:
        return ""
    _data, registers = _issue(
        descriptor,
        _ata_cdb(
            ATA_SMART,
            protocol=3,
            feature=ATA_SMART_RETURN_STATUS,
            lba_mid=0x4F,
            lba_high=0xC2,
        ),
        allow_ata_error=True,
    )
    return _smart_status_label(registers)


def _smart_status_label(registers: AtaRegisters | None) -> str:
    if registers is None:
        return ""
    if (registers.lba_mid, registers.lba_high) == (0x4F, 0xC2):
        return "Verified"
    if (registers.lba_mid, registers.lba_high) == (0xF4, 0x2C):
        return "Failing"
    return ""


def _password_data(password: bytes, *, enhanced: bool = False) -> bytes:
    if len(password) > 32:
        raise ValueError("ATA security password exceeds 32 bytes")
    control = 0x0002 if enhanced else 0
    return control.to_bytes(2, "little") + password.ljust(32, b"\0") + bytes(478)


def _security_command(
    descriptor: int,
    command: int,
    password: bytes,
    *,
    enhanced: bool = False,
    timeout_seconds: int = 15,
) -> None:
    try:
        _issue(
            descriptor,
            _ata_cdb(command, protocol=5, transfer="out"),
            direction=SG_DXFER_TO_DEV,
            data=_password_data(password, enhanced=enhanced),
            timeout_seconds=timeout_seconds,
        )
    except AtaError as exc:
        raise AtaError(f"ATA Security command {command:#04x} failed: {exc}") from exc


def validate_enhanced_erase(identity: AtaIdentity) -> None:
    if not identity.security_supported:
        raise AtaError("the drive does not report ATA Security support")
    if not identity.enhanced_erase_supported:
        raise AtaError("the drive does not report ATA Enhanced Security Erase support")
    if identity.security_enabled or identity.security_locked:
        raise AtaError("ATA Security is already enabled or locked; use disk shred --recover only for a toolbox erase")
    if identity.security_frozen:
        raise AtaError("ATA Security is frozen by the host and cannot be used until the drive is reconnected")


def probe_enhanced_erase(descriptor: int) -> AtaIdentity:
    identity = identify(descriptor)
    validate_enhanced_erase(identity)
    return identity


def enhanced_erase(descriptor: int, report: Callable[[str], None]) -> None:
    identity = probe_enhanced_erase(descriptor)
    estimate = identity.enhanced_erase_minutes
    report(f"ATA Enhanced Security Erase supported by {identity.model or 'the device'}.")
    report(f"Drive-reported estimate: {estimate} minutes." if estimate is not None else "Drive-reported estimate: unavailable.")
    timeout_seconds = min(MAX_TIMEOUT_SECONDS, max(30 * 60, ((estimate or 240) + 60) * 60))
    erase_sent = False
    try:
        _security_command(descriptor, ATA_SECURITY_SET_PASSWORD, TOOL_PASSWORD)
        report("Starting ATA Enhanced Security Erase; the drive does not provide live progress.")
        _issue(descriptor, _ata_cdb(ATA_SECURITY_ERASE_PREPARE, protocol=3))
        erase_sent = True
        _security_command(
            descriptor,
            ATA_SECURITY_ERASE_UNIT,
            TOOL_PASSWORD,
            enhanced=True,
            timeout_seconds=timeout_seconds,
        )
        erased = identify(descriptor)
        if erased.security_enabled or erased.security_locked:
            raise AtaError("the drive reports ATA Security still enabled after erase; use disk shred --recover")
    except (AtaError, OSError, KeyboardInterrupt):
        if not erase_sent:
            report("The drive erase command was not sent.")
            try:
                _security_command(descriptor, ATA_SECURITY_DISABLE_PASSWORD, TOOL_PASSWORD)
            except (AtaError, OSError):
                report("The temporary ATA password could not be cleared; use disk shred --recover after reconnecting.")
        else:
            report("The erase result is uncertain; use disk shred --recover after reconnecting if the drive is locked.")
        raise


def recover_enhanced_erase(descriptor: int, report: Callable[[str], None]) -> None:
    identity = identify(descriptor)
    if not identity.security_enabled:
        report("The drive has no active ATA Security password.")
        return
    if identity.security_frozen:
        raise AtaError("ATA Security is frozen by the host; reconnect the drive before recovery")
    if identity.security_locked:
        _security_command(descriptor, ATA_SECURITY_UNLOCK, TOOL_PASSWORD)
    _security_command(descriptor, ATA_SECURITY_DISABLE_PASSWORD, TOOL_PASSWORD)
    recovered = identify(descriptor)
    if recovered.security_enabled or recovered.security_locked:
        raise AtaError("the drive still reports ATA Security enabled after recovery")
    report("Toolbox's temporary ATA password was cleared; this does not prove an interrupted erase completed.")


def with_device(path: str, action: Callable[[int], str | None], *, writable: bool) -> str | None:
    flags = os.O_RDWR if writable else os.O_RDONLY
    descriptor = os.open(path, flags | getattr(os, "O_CLOEXEC", 0))
    try:
        return action(descriptor)
    finally:
        os.close(descriptor)
