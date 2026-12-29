from __future__ import annotations

from unittest.mock import call, patch

import pytest

from tool.disk import ata


def _identify_data(*, security: int = 0x21, smart_supported: bool = True, smart_enabled: bool = True) -> bytes:
    words = [0] * 256
    words[0] = 0x0C5A
    words[82] = int(smart_supported)
    words[85] = int(smart_enabled)
    words[90] = 68
    words[128] = security
    for start, value in ((10, "NA0EZ59T"), (27, "ST9500325AS")):
        encoded = value.ljust(20 if start == 10 else 40).encode("ascii")
        for index in range(0, len(encoded), 2):
            words[start + index // 2] = encoded[index] << 8 | encoded[index + 1]
    return b"".join(word.to_bytes(2, "little") for word in words)


def test_identify_parses_device_fields_and_erase_support() -> None:
    identity = ata.parse_identify(_identify_data())

    assert identity.model == "ST9500325AS"
    assert identity.serial == "NA0EZ59T"
    assert identity.smart_supported
    assert identity.smart_enabled
    assert identity.enhanced_erase_minutes == 68
    assert identity.security_supported
    assert identity.enhanced_erase_supported
    assert not identity.security_enabled
    assert not identity.security_frozen


def test_identify_rejects_non_text_device_fields() -> None:
    data = bytearray(_identify_data())
    data[54:56] = b"\x00\x00"

    with pytest.raises(ata.AtaError, match="invalid device data"):
        ata.parse_identify(bytes(data))


def test_ata_pass_through_encodes_identify_and_erase_commands() -> None:
    identify = ata._ata_cdb(ata.ATA_IDENTIFY_DEVICE, protocol=4, transfer="in")
    erase = ata._ata_cdb(ata.ATA_SECURITY_ERASE_UNIT, protocol=5, transfer="out")
    smart_status = ata._ata_cdb(
        ata.ATA_SMART,
        protocol=3,
        feature=ata.ATA_SMART_RETURN_STATUS,
        lba_mid=0x4F,
        lba_high=0xC2,
    )

    assert identify == bytes.fromhex("85 08 0e 00 00 00 01 00 00 00 00 00 00 00 ec 00")
    assert erase == bytes.fromhex("85 0a 06 00 00 00 01 00 00 00 00 00 00 00 f4 00")
    assert smart_status == bytes.fromhex("85 06 00 00 da 00 00 00 00 00 4f 00 c2 00 b0 00")


def test_ata_return_descriptor_exposes_smart_status_registers() -> None:
    sense = bytes.fromhex("72 00 00 00 00 00 00 0e 09 0c 00 00 00 00 00 00 00 4f 00 c2 00 40")

    assert ata._ata_registers(sense) == ata.AtaRegisters(status=0x40, error=0, lba_mid=0x4F, lba_high=0xC2)


def test_smart_status_maps_the_ata_return_registers() -> None:
    assert ata._smart_status_label(ata.AtaRegisters(0x50, 0, 0x4F, 0xC2)) == "Verified"
    assert ata._smart_status_label(ata.AtaRegisters(0x51, 4, 0xF4, 0x2C)) == "Failing"
    assert ata._smart_status_label(None) == ""


def test_enhanced_erase_refuses_before_any_security_command_when_frozen() -> None:
    identity = ata.parse_identify(_identify_data(security=0x29))

    with pytest.raises(ata.AtaError, match="frozen"):
        ata.validate_enhanced_erase(identity)


def test_enhanced_erase_uses_reported_timeout_and_enhanced_mode() -> None:
    identity = ata.parse_identify(_identify_data())
    with (
        patch.object(ata, "identify", side_effect=(identity, identity)),
        patch.object(ata, "_security_command") as security_command,
        patch.object(ata, "_issue") as issue,
    ):
        ata.enhanced_erase(3, lambda _message: None)

    security_command.assert_has_calls(
        [
            call(3, ata.ATA_SECURITY_SET_PASSWORD, ata.TOOL_PASSWORD),
            call(
                3,
                ata.ATA_SECURITY_ERASE_UNIT,
                ata.TOOL_PASSWORD,
                enhanced=True,
                timeout_seconds=128 * 60,
            ),
        ]
    )
    issue.assert_called_once_with(3, ata._ata_cdb(ata.ATA_SECURITY_ERASE_PREPARE, protocol=3))


def test_enhanced_erase_rejects_unsupported_device_before_setting_password() -> None:
    identity = ata.parse_identify(_identify_data(security=0x01))
    with (
        patch.object(ata, "identify", return_value=identity),
        patch.object(ata, "_security_command") as security_command,
        pytest.raises(ata.AtaError, match="Enhanced Security Erase support"),
    ):
        ata.enhanced_erase(3, lambda _message: None)

    security_command.assert_not_called()


def test_setup_failure_clears_password_and_never_sends_erase() -> None:
    identity = ata.parse_identify(_identify_data())
    messages: list[str] = []
    with (
        patch.object(ata, "identify", return_value=identity),
        patch.object(ata, "_security_command", side_effect=(ata.AtaError("setup failed"), None)) as security_command,
        patch.object(ata, "_issue") as issue,
        pytest.raises(ata.AtaError, match="setup failed"),
    ):
        ata.enhanced_erase(3, messages.append)

    security_command.assert_has_calls(
        [
            call(3, ata.ATA_SECURITY_SET_PASSWORD, ata.TOOL_PASSWORD),
            call(3, ata.ATA_SECURITY_DISABLE_PASSWORD, ata.TOOL_PASSWORD),
        ]
    )
    issue.assert_not_called()
    assert "The drive erase command was not sent." in messages


def test_security_payload_selects_enhanced_erase_and_pads_password() -> None:
    data = ata._password_data(ata.TOOL_PASSWORD, enhanced=True)

    assert len(data) == 512
    assert data[:2] == b"\x02\x00"
    assert data[2 : 2 + len(ata.TOOL_PASSWORD)] == ata.TOOL_PASSWORD
    assert not any(data[2 + len(ata.TOOL_PASSWORD) :])
