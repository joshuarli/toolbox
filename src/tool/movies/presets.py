# BPP settings for H.265 VideoToolbox output. HQ stays quality-driven VBR with
# a cap; UHQ uses fixed bitrate because VT ignores normal average bitrate mode.
HQ_BPP_CEILING = 0.075
WEB_BPP_TARGET = 0.013
UHQ_BPP_TARGET = 0.070


PRESETS = {
    "hq": {
        "desc": "H.265/VT q85 VBR cap 0.075 BPP 10-bit  AAC-LC/AT 256k(stereo)/scaled(surround)  MP4  hvc1/faststart",
        "encoder": "vt",
        "q": 85,
        "bpp_ceiling": HQ_BPP_CEILING,
        "scale": None,
    },
    "hq-720": {
        "desc": "H.265/VT q85 VBR cap 0.075 BPP 10-bit capped to 720p  AAC-LC/AT 256k(stereo)/scaled(surround)  MP4  hvc1/faststart",
        "encoder": "vt",
        "q": 85,
        "bpp_ceiling": HQ_BPP_CEILING,
        "scale": 720,
    },
    "sq-720": {
        "desc": "H.265/VT q60 CQ 10-bit capped to 720p  AAC-LC/AT 256k(stereo)/scaled(surround)  MP4  hvc1/faststart",
        "encoder": "vt",
        "q": 60,
        "scale": 720,
    },
    "web": {
        "desc": "H.265/VT fixed 0.013 BPP 10-bit size-preserving web re-encode  AAC-LC/AT source-capped  MP4  hvc1/faststart",
        "encoder": "vt",
        "q": None,
        "bpp_target": WEB_BPP_TARGET,
        "constant_bit_rate": True,
        "scale": None,
    },
    "uhq": {
        "desc": "H.265/VT fixed 0.070 BPP 10-bit  AAC-LC/AT 256k(stereo)/scaled(surround)  MP4  hvc1/faststart",
        "encoder": "vt",
        "q": None,
        "bpp_target": UHQ_BPP_TARGET,
        "constant_bit_rate": True,
        "scale": None,
    },
    "x265-hq": {
        "desc": "libx265 CRF 22 slow 10-bit  AAC-LC/AT 256k(stereo)/scaled(surround)  MP4  hvc1/faststart",
        "encoder": "x265",
        "crf": 22,
        "scale": None,
    },
}
