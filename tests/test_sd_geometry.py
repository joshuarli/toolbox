import pytest
from test_sd import _plist_dict

from tool import sd


@pytest.mark.parametrize("field", ["TotalSize", "DeviceBlockSize"])
@pytest.mark.parametrize("value", [-1, 0, 1])
def test_disk_geometry_must_be_positive(field, value):
    info = sd.DiskInfo.from_plist(_plist_dict(**{field: value}))
    if value > 0:
        sd.validate_target(info, {"disk7"})
    else:
        with pytest.raises(sd.SafetyError, match="invalid geometry"):
            sd.validate_target(info, {"disk7"})
