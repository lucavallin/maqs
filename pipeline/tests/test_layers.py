import pytest

from maqs.layers import LAYER_ORDER, LAYER_SCHEMA_VERSION, STANDARD_LAYERS, output_name


def test_layers_run_in_one_order_with_terrain_hd_opt_in():
    # The CLI's default layers are STANDARD_LAYERS and its build order LAYER_ORDER: this is the one
    # test that spells LAYER_ORDER out (the next spells out STANDARD_LAYERS).
    assert LAYER_ORDER == (
        "basemap",
        "landcover",
        "terrain",
        "terrain-hd",
        "trails",
        "places",
        "curvature",
        "boundaries",
    )
    assert [layer for layer in LAYER_ORDER if layer != "terrain-hd"] == list(STANDARD_LAYERS)


def test_every_standard_layer_has_schema_version_one_today():
    assert STANDARD_LAYERS == (
        "basemap",
        "landcover",
        "terrain",
        "trails",
        "places",
        "curvature",
        "boundaries",
    )
    assert {LAYER_SCHEMA_VERSION[layer] for layer in STANDARD_LAYERS} == {1}
    assert LAYER_SCHEMA_VERSION["terrain-hd"] == 1


def test_output_name_carries_the_schema_version():
    assert output_name("veneto", "trails", "sqlite") == "veneto-trails.v1.sqlite"
    assert (
        output_name("croatia", "terrain", "pmtiles", "detail")
        == "croatia-terrain-detail.v1.pmtiles"
    )
    assert (
        output_name("base-triveneto", "basemap", "pmtiles") == "base-triveneto-basemap.v1.pmtiles"
    )


def test_output_name_rejects_an_unknown_layer():
    with pytest.raises(KeyError):
        output_name("veneto", "roads", "sqlite")
