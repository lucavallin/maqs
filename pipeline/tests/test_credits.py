import re

import pytest

from maqs.config import load_config
from maqs.credits import DATA_LICENSE, END, START, CreditsError, credits_section

TEXT = DATA_LICENSE.read_text(encoding="utf-8")
CONFIG = load_config(DATA_LICENSE.parent / "config" / "regions.yaml")
PUBLISHED = [r.id for r in CONFIG.regions if not r.fixture]


def test_every_published_region_together_print_the_files_section_word_for_word():
    """Holds only when every region of regions.yaml is in the table and every id in the table is a
    region, so a new region needs its height models looked up before it can be released."""
    assert credits_section(PUBLISHED) == TEXT.split(START)[1].split(END)[0]


@pytest.mark.parametrize("region", PUBLISHED)
def test_every_region_is_credited_with_the_world_model(region):
    rows = [line for line in credits_section([region]).splitlines() if f"| {region} |" in line]
    assert "`glo30`" in rows[0]


def test_a_release_prints_only_the_rows_and_ids_of_its_regions():
    text = credits_section(["croatia"])
    ids = re.findall(r"`([a-z0-9]+)` \| croatia \|", text)
    assert ids == ["glo30", "tinitaly", "at1", "at10", "atkaernten", "si"]
    assert "swisstopo" not in text and "veneto" not in text


def test_the_credits_carry_the_sentences_and_links_their_licences_ask_for():
    text = credits_section(["veneto"])
    for needed in (
        "https://opendatacommons.org/licenses/odbl/1-0/",
        "© ESA WorldCover project 2021 / Contains modified Copernicus Sentinel data (2021)"
        " processed by ESA WorldCover consortium",
        "produced using Copernicus WorldDEM-30 © DLR e.V. 2010-2014 and © Airbus Defence and Space"
        " GmbH 2014-2018 provided under COPERNICUS by the European Union and ESA; all rights"
        " reserved",
        "The organisations in charge of the Copernicus programme by law or by delegation do not"
        " incur any liability for any use of the Copernicus WorldDEM-30",
        "https://doi.org/10.13127/tinitaly/1.1",
        "https://creativecommons.org/licenses/by/4.0/",
    ):
        assert needed in text, needed


def test_every_link_in_the_credits_works_on_a_release_page_too():
    # A relative link points somewhere else there.
    links = re.findall(r"\]\(([^)]*)\)", credits_section(PUBLISHED))
    assert links and [link for link in links if not re.match(r"https?://", link)] == []


def test_a_region_without_a_height_model_is_refused():
    with pytest.raises(CreditsError, match="no height model for atlantis, mu"):
        credits_section(["veneto", "mu", "atlantis"])


@pytest.mark.parametrize(
    "text", ["", START, TEXT.replace(START, ""), TEXT + END, f"{END}{START}"], ids=range(5)
)
def test_a_file_without_one_marked_section_is_refused(text):
    with pytest.raises(CreditsError, match="credits:start"):
        credits_section(["veneto"], text)
