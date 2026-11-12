import pytest
from mutagen.flac import Picture

from tool.music.metadata import Metadata
from tool.music.tag import _identity_clears
from tool.music.tags import read_tags, write_tags

REC_OLD = "1db8dba2-0d42-43e2-94d7-0a6a8df7d2d7"
REC_NEW = "9f3c4f64-5b1e-4b3d-9b5d-0f6f4a6c0f2e"
TRACK_OLD = "82185c30-f97f-4b1b-8c70-a0bd3d077649"
TRACK_NEW = "2aabd1c8-3793-4848-ba05-acf7ddd4b9ce"
ALBUM_OLD = "490a58ac-6f2d-482e-8915-b703e229794b"
ALBUM_NEW = "790a58ac-6f2d-482e-8915-b703e2297000"
GROUP_OLD = "4cda8183-371b-4189-bcb1-265bd0ff4b5f"
GROUP_NEW = "5dda8183-371b-4189-bcb1-265bd0ff4b60"
ARTIST_ID = "11111111-1111-4111-8111-111111111111"
ALBUM_ARTIST_ID = "22222222-2222-4222-8222-222222222222"
WORK_ID = "33333333-3333-4333-8333-333333333333"
FINGERPRINT = "AQABzrAbzrAbzrAbzrAbzrAbzrA"

FORMATS = ["flac_file", "m4a_file", "mp3_file"]


def old_identity() -> Metadata:
    return Metadata(
        title="It Gets Easier",
        artist="Kalandra & Friends",
        album="The Line (Deluxe)",
        albumartist="Various Artists",
        albumartistsort="Various Artists",
        tracknumber="11",
        totaltracks="14",
        discnumber="2",
        totaldiscs="2",
        date="2020-10-23",
        originaldate="2019-05",
        releasecountry="NO",
        releasestatus="Official",
        releasetype=["album", "compilation"],
        media="CD",
        label=["By Norse Music"],
        catalognumber=["BNM017CD"],
        barcode="612608050884",
        isrc=["NONAT2001110"],
        musicbrainz_recordingid=REC_OLD,
        musicbrainz_trackid=TRACK_OLD,
        musicbrainz_albumid=ALBUM_OLD,
        musicbrainz_releasegroupid=GROUP_OLD,
        musicbrainz_artistid=[ARTIST_ID],
        musicbrainz_albumartistid=[ALBUM_ARTIST_ID],
        musicbrainz_workid=[WORK_ID],
        acoustid_id="acoustid-test-id",
        acoustid_fingerprint=FINGERPRINT,
        composer=["Jogeir Daae Maeland"],
    )


def _clears(path: str, new: Metadata) -> list[str]:
    current = read_tags(path)
    return _identity_clears(current, new)


@pytest.mark.parametrize("fmt", FORMATS)
def test_bare_recording_selection_clears_release_identity_keeps_text(request, fmt: str) -> None:
    path = request.getfixturevalue(fmt)
    old = old_identity()
    write_tags(path, old)

    new = Metadata(title="It Gets Easier", artist="Kalandra & Friends", musicbrainz_recordingid=REC_OLD)
    write_tags(path, new, clear=_clears(path, new))

    disk = read_tags(path)
    assert disk.musicbrainz_recordingid == REC_OLD
    assert disk.album == "The Line (Deluxe)"
    assert disk.tracknumber == "11"
    assert disk.artist == "Kalandra & Friends"
    for field in (
        "musicbrainz_trackid",
        "musicbrainz_albumid",
        "musicbrainz_releasegroupid",
        "musicbrainz_albumartistid",
        "date",
        "originaldate",
        "releasecountry",
        "releasestatus",
        "media",
        "label",
        "catalognumber",
        "barcode",
    ):
        assert not getattr(disk, field), field
    assert disk.releasetype == []
    assert disk.musicbrainz_workid == [WORK_ID]
    assert disk.musicbrainz_artistid == [ARTIST_ID]
    assert disk.isrc == ["NONAT2001110"]
    assert disk.composer == ["Jogeir Daae Maeland"]
    assert not disk.is_complete()


@pytest.mark.parametrize("fmt", FORMATS)
def test_changed_recording_clears_release_identity(request, fmt: str) -> None:
    path = request.getfixturevalue(fmt)
    old = old_identity()
    write_tags(path, old)

    new = Metadata(
        title="It Gets Easier",
        artist="Kalandra & Friends",
        musicbrainz_recordingid=REC_NEW,
        acoustid_fingerprint="fresh-fingerprint",
    )
    write_tags(path, new, clear=_clears(path, new))

    disk = read_tags(path)
    assert disk.musicbrainz_recordingid == REC_NEW
    assert disk.acoustid_fingerprint == "fresh-fingerprint"
    assert disk.musicbrainz_albumid is None
    assert disk.musicbrainz_trackid is None
    assert disk.musicbrainz_releasegroupid is None
    assert disk.barcode is None
    assert disk.label == []
    assert not disk.is_complete()


@pytest.mark.parametrize("fmt", FORMATS)
def test_changed_release_replaces_edition_fields_and_clears_unsupplied(request, fmt: str) -> None:
    path = request.getfixturevalue(fmt)
    old = old_identity()
    write_tags(path, old)

    new = Metadata(
        title="It Gets Easier",
        artist="Kalandra & Friends",
        musicbrainz_recordingid=REC_OLD,
        musicbrainz_albumid=ALBUM_NEW,
        musicbrainz_releasegroupid=GROUP_NEW,
        musicbrainz_trackid=TRACK_NEW,
        date="2024-01-01",
        releasetype=["album"],
    )
    write_tags(path, new, clear=_clears(path, new))

    disk = read_tags(path)
    assert disk.musicbrainz_albumid == ALBUM_NEW
    assert disk.musicbrainz_releasegroupid == GROUP_NEW
    assert disk.musicbrainz_trackid == TRACK_NEW
    assert disk.date == "2024-01-01"
    assert disk.releasetype == ["album"]
    assert disk.barcode is None
    assert disk.catalognumber == []
    assert disk.media is None
    assert disk.label == []
    assert disk.musicbrainz_recordingid == REC_OLD


@pytest.mark.parametrize("fmt", FORMATS)
def test_same_identity_enrichment_is_pure_patch(request, fmt: str) -> None:
    path = request.getfixturevalue(fmt)
    old = old_identity()
    write_tags(path, old)

    new = Metadata(
        title="It Gets Easier (Remastered)",
        musicbrainz_recordingid=REC_OLD,
        musicbrainz_trackid=TRACK_OLD,
        musicbrainz_albumid=ALBUM_OLD,
        musicbrainz_releasegroupid=GROUP_OLD,
        isrc=["NONAT2001110"],
    )
    clear = _clears(path, new)
    assert clear == []
    write_tags(path, new, clear=clear)

    disk = read_tags(path)
    assert disk.title == "It Gets Easier (Remastered)"
    assert disk.musicbrainz_albumid == ALBUM_OLD
    assert disk.musicbrainz_trackid == TRACK_OLD
    assert disk.barcode == "612608050884"
    assert disk.label == ["By Norse Music"]


@pytest.mark.parametrize("fmt", FORMATS)
def test_cleared_fields_are_removed_not_blanked(request, fmt: str) -> None:
    path = request.getfixturevalue(fmt)
    old = old_identity()
    write_tags(path, old)

    new = Metadata(title="It Gets Easier", musicbrainz_recordingid=REC_OLD)
    write_tags(path, new, clear=_clears(path, new))

    disk = read_tags(path)
    assert disk.musicbrainz_albumid is None
    assert disk.musicbrainz_trackid is None


def test_artwork_survives_identity_invalidation(request) -> None:
    path = request.getfixturevalue("flac_file")
    old = old_identity()
    write_tags(path, old)

    picture = Picture()
    picture.type = 3
    picture.mime = "image/png"
    picture.data = b"not really a png, just bytes"
    import mutagen.flac as flac_module

    audio = flac_module.FLAC(path)
    audio.clear_pictures()
    audio.add_picture(picture)
    audio.save()

    new = Metadata(title="It Gets Easier", musicbrainz_recordingid=REC_OLD)
    write_tags(path, new, clear=_clears(path, new))

    audio = flac_module.FLAC(path)
    assert len(audio.pictures) == 1
    assert audio.pictures[0].data == b"not really a png, just bytes"


def test_clear_and_write_overlap_is_rejected(request) -> None:
    path = request.getfixturevalue("flac_file")

    with pytest.raises(ValueError, match="both written and cleared"):
        write_tags(path, Metadata(title="X"), clear=["title"])


def test_unknown_clear_field_is_rejected(request) -> None:
    path = request.getfixturevalue("flac_file")

    with pytest.raises(ValueError, match="unknown tags"):
        write_tags(path, Metadata(title="X"), clear=["not_a_field"])
