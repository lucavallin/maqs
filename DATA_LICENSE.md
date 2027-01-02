# Data licence and attribution

The data maqs publishes is derived from the sources below. Anyone who redistributes or displays it must carry these notices; [Using the data](#using-the-data) says how. The Swift package's `MapAttributionView` shows the ones for the sources the map draws.

The section *Credits*, between the two comments that mark it, is also printed on the page of every data release, with the rows and region ids of that release (`pipeline/src/maqs/credits.py`), and written into the metadata of the trails and places tile files and of the trails database, with those of their region. It is the one place to change a credit.

<!-- credits:start -->
## Credits

The Apache licence of this repository covers the code, not the data files. These are the data's licences and credits, as of 2027-01-01.

### OpenStreetMap: basemap, land cover, trails, places, curvature and boundaries

Map data [© OpenStreetMap contributors](https://www.openstreetmap.org/copyright), available under the [Open Database License (ODbL) 1.0](https://opendatacommons.org/licenses/odbl/1-0/). The files made from it are under the ODbL as well.

Changed: VersaTiles made the basemap's vector tiles, and maqs cut them to the regions, at zooms 0 to 14. maqs made the trails, places, curvature and boundaries files from OpenStreetMap extracts.

### ESA WorldCover: land cover

© ESA WorldCover project 2021 / Contains modified Copernicus Sentinel data (2021) processed by ESA WorldCover consortium. Licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), from https://esa-worldcover.org/en/data-access.

Changed: VersaTiles turned it into simplified vector tiles with OpenStreetMap's land use burned in, and maqs cut them to the regions, at zooms 0 to 10. The land cover is in the land cover files and, before November 2026, in the basemap files.

### Height models: terrain, and the ascent and descent of trails

The terrain comes from [Mapterhorn](https://mapterhorn.com/attribution), which merges open height models of many producers.

Changed: Mapterhorn merged, resampled and rounded the height models and cut them into tiles, VersaTiles repackaged the tiles, and maqs cut them to the regions, at zooms 0 to 12, or 0 to 11 with a second file for zoom 12. maqs also computed the ascent and descent of trails from them.

The Copernicus model GLO-30 is in every region, because it fills what no finer model covers. Its licence asks for these two sentences:

> produced using Copernicus WorldDEM-30 © DLR e.V. 2010-2014 and © Airbus Defence and Space GmbH 2014-2018 provided under COPERNICUS by the European Union and ESA; all rights reserved

> The organisations in charge of the Copernicus programme by law or by delegation do not incur any liability for any use of the Copernicus WorldDEM-30

These are the height models by region. A region's file covers a box and a ring of one tile around it, so it holds heights of its neighbours too. The list is generous: it names every model that Mapterhorn's [coverage index](https://download.mapterhorn.com/coverage-index.pmtiles) of 14 September 2026 has in the region's tiles at zooms 10 to 12, even where a finer one hides it. The tiles of the lower zooms are larger and reach further, up to the whole world at zoom 0; for those, [Mapterhorn's list](https://mapterhorn.com/attribution) ([as JSON](https://download.mapterhorn.com/attribution.json)) names every producer.

| Height model | Credit | Licence | Mapterhorn's id | Regions |
|---|---|---|---|---|
| [COPERNICUS GLO-30](https://dataspace.copernicus.eu/explore-data/data-collections/copernicus-contributing-missions/collections-description/COP-DEM) | The Copernicus notice above | [Copernicus licence for GLO-30](https://github.com/mapterhorn/mapterhorn/blob/main/source-catalog/glo30/LICENSE.pdf) | `glo30` | triveneto, veneto, friuli-venezia-giulia, trentino-alto-adige, lombardia, piemonte-valle-d-aosta, liguria, emilia-romagna, toscana, austria-west, austria-east, switzerland, slovenia, bayern, baden-wuerttemberg, rheinland-pfalz, rhone-alpes, provence-alpes-cote-d-azur, croatia |
| [TINITALY, a digital elevation model of Italy with a 10 meters cell size (Version 1.1)](https://tinitaly.pi.ingv.it/Download_Area1_1.html) | Tarquini S., I. Isola, M. Favalli, A. Battistini, G. Dotta (2023). TINITALY, a digital elevation model of Italy with a 10 meters cell size (Version 1.1). Istituto Nazionale di Geofisica e Vulcanologia (INGV). https://doi.org/10.13127/tinitaly/1.1 | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | `tinitaly` | triveneto, veneto, friuli-venezia-giulia, trentino-alto-adige, lombardia, piemonte-valle-d-aosta, liguria, emilia-romagna, toscana, austria-west, austria-east, switzerland, slovenia, bayern, rhone-alpes, provence-alpes-cote-d-azur, croatia |
| [DTM 5X5 - Modello digitale del terreno (ed. 2015)](https://geodati.gov.it/geoportale/eng/metadata-search-results?keyword=dfc98d60-5f02-4a2b-8113-5ad24cc53a9c) | Regione Lombardia | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | `itlombardia` | triveneto, veneto, trentino-alto-adige, lombardia, piemonte-valle-d-aosta, liguria, emilia-romagna, toscana, austria-west, switzerland |
| [RIPRESA AEREA ICE 2009-2011 - DTM 5](https://www.geoportale.piemonte.it/geonetwork/srv/api/records/r_piemon:224de2ac-023e-441c-9ae0-ea493b217a8e) | Regione Piemonte - A1613B - Sistema informativo territoriale e ambientale | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | `itpiemonte` | lombardia, piemonte-valle-d-aosta, liguria, emilia-romagna, toscana, switzerland, rhone-alpes, provence-alpes-cote-d-azur |
| [Modello Digitale del Terreno (DTM)](https://geoportale.regione.vda.it/download/dtm/) | Dati estratti dal Modello Digitale del Terreno (DTM) della Regione Autonoma Valle d'Aosta | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | `itaosta` | piemonte-valle-d-aosta, switzerland, rhone-alpes, provence-alpes-cote-d-azur |
| [LiDAR PAT 2014 integrato con voli 2018 ed il LiDAR 2011 di Campolongo](https://siat.provincia.tn.it/geonetwork/srv/api/records/p_TN:9ea7434a-9f0e-4a50-a813-faaf049ce4fe) | Provincia Autonoma di Trento - Ufficio Sistemi Informativi - Servizio autorizzazioni e valutazioni ambientali | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) in the Province's own record; Mapterhorn's list says [CC BY 2.5 IT](https://creativecommons.org/licenses/by/2.5/it/) | `ittrentino` | triveneto, veneto, friuli-venezia-giulia, trentino-alto-adige, lombardia, austria-west, switzerland |
| [Digitales Geländemodell (DGM 2,5m)](https://natur-raum.provinz.bz.it/de/digitale-hohenmodelle) | Amt für Landesplanung und Kartografie, Autonome Provinz Bozen | [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) | `itbozen` | triveneto, veneto, friuli-venezia-giulia, trentino-alto-adige, lombardia, austria-west, austria-east, switzerland, bayern |
| [Digitales Geländehöhenmodell (ALS-DGM) - Höhenraster](https://www.bev.gv.at/Services/Produkte/Digitales-Gelaendehoehenmodell/ALS-Hoehenraster.html) | BEV - Bundesamt für Eich- und Vermessungswesen | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | `at1` | triveneto, veneto, friuli-venezia-giulia, trentino-alto-adige, lombardia, austria-west, austria-east, switzerland, slovenia, bayern, baden-wuerttemberg, croatia |
| [Digital Elevation Modell (DEM) Austria](https://www.data.gv.at/datasets/b5de6975-417b-4320-afdb-eb2a9e2a1dbf?locale=de) | geoland.at, Land Kärnten - data.gv.at | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | `at10` | triveneto, veneto, friuli-venezia-giulia, trentino-alto-adige, lombardia, austria-west, austria-east, switzerland, slovenia, bayern, baden-wuerttemberg, croatia |
| [Digitales Gelände- und Oberflächenmodell Kärnten](https://www.data.gv.at/katalog/dataset/c4352e0c-f811-4c59-bdac-4ba199684fc2) | ktn.gv.at. Land Kärnten - data.gv.at | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | `atkaernten` | triveneto, veneto, friuli-venezia-giulia, trentino-alto-adige, austria-west, austria-east, slovenia, bayern, croatia |
| [Digitales Geländemodell 1 m (DGM) Land Salzburg](https://www.data.gv.at/katalog/dataset/093d4dec-8397-4faf-b690-b8cbe9a9dc31) | salzburg.gv.at. Land Salzburg | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | `atsalzburg` | triveneto, veneto, friuli-venezia-giulia, trentino-alto-adige, austria-west, austria-east, slovenia, bayern |
| [Digitales Geländemodell (DGM) Land Oberösterreich](https://www.data.gv.at/katalog/dataset/d8f39b43-f52b-4387-9b6d-b93b412a2fc2) | land-oberoesterreich.gv.at. Land Oberösterreich | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | `atoberoesterreich` | triveneto, austria-west, austria-east, bayern |
| [Digitales Geländemodell 5 Meter - Burgenland](https://www.burgenland.at/service/open-government-data/bestandsliste/detail/digitales-gelaendemodell-5-meter-burgenland/) | burgenland.at. Land Burgenland | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | `atburgenland` | austria-east, slovenia |
| [DMR - digitalni model reliefa](http://www.evode.gov.si/index.php?id=87) | Agencija Republike Slovenije za okolje (Slovenian Environment Agency, ARSO), DMR - digitalni model reliefa, laser scanning of 2011 to 2015, downloaded in 2025 | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | `si` | triveneto, veneto, friuli-venezia-giulia, austria-west, austria-east, slovenia, croatia |
| [swissALTI3D](https://www.swisstopo.admin.ch/en/height-model-swissalti3d) | ©swisstopo (Federal Office of Topography swisstopo) | [swisstopo's terms for free geodata](https://www.swisstopo.admin.ch/en/terms-of-use-free-geodata-and-geoservices) | `swissalti3d` | triveneto, veneto, trentino-alto-adige, lombardia, piemonte-valle-d-aosta, austria-west, switzerland, bayern, baden-wuerttemberg, rhone-alpes |
| [DTM Kanton Zürich](https://data.stadt-zuerich.ch/dataset/ktzh_digitales_terrainmodell__dtm__2021_bis_2022__ogd_) | Kanton Zürich, Amt für Raumentwicklung, Abteilung Geoinformation | [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) | `chzh` | switzerland, bayern, baden-wuerttemberg |
| [Digitales Geländemodell 1m (DGM1)](https://geodaten.bayern.de/opengeodata/OpenDataDetail.html?pn=dgm1) | Bayerische Vermessungsverwaltung – [www.geodaten.bayern.de](https://www.geodaten.bayern.de) (Daten verändert) | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | `debayern` | triveneto, trentino-alto-adige, austria-west, austria-east, switzerland, bayern, baden-wuerttemberg, rheinland-pfalz |
| [DGM 1 Baden-Württemberg](https://www.lgl-bw.de/Produkte/Open-Data/), [Baden-Württemberg DGM ALS_3](https://www.lgl-bw.de/Produkte/3D-Produkte/Digitale-Gelaendemodelle/) | Datenquelle: LGL, www.lgl-bw.de, dl-de/by-2-0. Daten geändert | [dl-de/by-2-0](https://www.govdata.de/dl-de/by-2-0) | `debw`, `debw025` | austria-west, switzerland, bayern, baden-wuerttemberg, rheinland-pfalz |
| [Digitales Geländemodell Gitterweite 1 m](https://lvermgeo.rlp.de/geodaten-geoshop/open-data) | ©GeoBasis-DE / LVermGeoRP 2025, dl-de/by-2-0, www.lvermgeo.rlp.de [Daten bearbeitet] | [dl-de/by-2-0](https://www.govdata.de/dl-de/by-2-0) | `derlp` | bayern, baden-wuerttemberg, rheinland-pfalz |
| [DGM 1 Saarland](https://registry.gdi-de.org/id/de.sl/81bca7e2-86af-4784-b8d3-a72c28305c73) | © GeoBasis DE/LVGL-SL (2025), dl-de/by-2-0. Daten geändert | [dl-de/by-2-0](https://www.govdata.de/dl-de/by-2-0) | `desaarland` | baden-wuerttemberg, rheinland-pfalz |
| [Digitales Geländemodell (DGM1)](https://www.geodaten.sachsen.de/downloadbereich-digitale-hoehenmodelle-4851.html) | Quelle: GeoSN, dl-de/by-2-0. Daten geändert | [dl-de/by-2-0](https://www.govdata.de/dl-de/by-2-0) | `desachsen` | bayern |
| [DGM - Digitales Geländemodell](https://www.lvermgeo.sachsen-anhalt.de/de/gdp-dgm-dom-lsa.html) | © GeoBasis-DE / [LVermGeo ST](https://geodatenportal.sachsen-anhalt.de), [dl-de/by-2-0](https://www.govdata.de/dl-de/by-2-0). Daten geändert | [dl-de/by-2-0](https://www.govdata.de/dl-de/by-2-0) | `desachsenanhalt` | bayern |
| [DGM 1 Thüringen](https://tlbg.thueringen.de/geobasisdaten/3d-informationen/digitale-gelaendemodelle#c75998) | © GDI-Th. Daten geändert | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) in the state's own record; Mapterhorn's list says [dl-de/by-2-0](https://www.govdata.de/dl-de/by-2-0) | `dethueringen` | bayern |
| [ATKIS-DGM 1](https://www.metaver.de/trefferanzeige?docuuid=dbf48a95-b44d-48b3-a5b4-981e4c1bd8e6) | Hessisches Ministerium für Umwelt, Klimaschutz, Landwirtschaft und Verbraucherschutz | [dl-de/zero-2-0](https://www.govdata.de/dl-de/zero-2-0) | `dehessen` | bayern, baden-wuerttemberg, rheinland-pfalz |
| [Digitales Geländemodell - Rasterweite 1 m](https://www.opengeodata.nrw.de/produkte/geobasis/hm/dgm1_tiff/dgm1_tiff/) | Ministerium des Innern des Landes Nordrhein-Westfalen | [dl-de/zero-2-0](https://www.govdata.de/dl-de/zero-2-0) | `denrw` | bayern, rheinland-pfalz |
| [MNT LiDAR HD](https://www.data.gouv.fr/datasets/mnt-lidar-hd) | Institut national de l'information géographique et forestière IGN | [Licence Ouverte 2.0](https://github.com/etalab/licence-ouverte/blob/master/open-licence.md) | `frhd2154b`, `frhd2154d`, `frhd2154e` | piemonte-valle-d-aosta, liguria, toscana, switzerland, baden-wuerttemberg, rheinland-pfalz, rhone-alpes, provence-alpes-cote-d-azur |
| [RGE ALTI® 1m Metropolitan France, RGE ALTI® 5m Metropolitan France](https://geoservices.ign.fr/rgealti) | Institut national de l'information géographique et forestière IGN | [Licence Ouverte 2.0](https://github.com/etalab/licence-ouverte/blob/master/open-licence.md) | `frrgealti1metro`, `frrgealti5metro` | piemonte-valle-d-aosta, liguria, switzerland, baden-wuerttemberg, rheinland-pfalz, rhone-alpes, provence-alpes-cote-d-azur |
| [RGE ALTI® 1m Corsica, RGE ALTI® 5m Corsica](https://geoservices.ign.fr/rgealti) | Institut national de l'information géographique et forestière IGN | [Licence Ouverte 2.0](https://github.com/etalab/licence-ouverte/blob/master/open-licence.md) | `frrgealti1corse`, `frrgealti5corse` | toscana |
| [Digital Terrain Model of the Czech Republic, 4th generation (DMR 4G), INSPIRE theme Elevation (EL) - GRID 5 m](https://geoportal.cuzk.cz/Default.aspx?lng=EN&mode=TextMeta&side=vyskopis&metadataID=CZ-CUZK-EL) | cuzk.gov.cz. Land Survey Office | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | `cz` | austria-east, bayern |
| [DMR v 5.0](https://geoportal.gov.sk/gallery/datasets/detail/c310bf1e-68a0-43b9-9955-c7dad13a93aa) | ÚGKK SR | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | `sk` | austria-east |
| [LiDAR 2019 - Modèle numérique de terrain (MNT)](https://data.public.lu/fr/datasets/lidar-2019-modele-numerique-de-terrain-mnt/) | Administration du cadastre et de la topographie Luxembourg | [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) | `lu` | rheinland-pfalz |
| [Relief de la Wallonie - Modèle Numérique de Terrain (MNT) 2021-2022](https://geoportail.wallonie.be/catalogue/a004e570-99d6-4fe5-b83d-49b774409278.html) | Service public de Wallonie (SPW) - Relief de la Wallonie - Modèle Numérique de Terrain (MNT) 2021-2022 (2024-01-23), https://geodata.wallonie.be/id/a004e570-99d6-4fe5-b83d-49b774409278. Données modifiées | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | `bewallonie` | rheinland-pfalz |
| [Digitaal Hoogtemodel Vlaanderen II, DTM, raster, 1 m](https://www.vlaanderen.be/datavindplaats/catalogus/digitaal-hoogtemodel-vlaanderen-ii-dtm-raster-1-m) | agentschap Digitaal Vlaanderen, 2025 | [Model license for free reuse](https://www.vlaanderen.be/digitaal-vlaanderen/onze-diensten-en-platformen/open-data/voorwaarden-voor-het-hergebruik-van-overheidsinformatie/modellicentie-gratis-hergebruik) | `beflanders` | rheinland-pfalz |
| [Actueel Hoogtebestand Nederland, AHN5 5m](https://www.ahn.nl/dataroom) | AHN.nl | [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) | `nlahn5lowresfilled` | rheinland-pfalz |

### No warranty, no endorsement

The data comes as it is, without any warranty. It has errors and gaps and can be out of date, so don't rely on it for navigation or safety. No producer named here endorses maqs, its data or what is made with it, and none of them is liable for it.

### If you use the data

- **On a map or a picture,** show `© OpenStreetMap contributors`, `ESA WorldCover 2021 (CC BY 4.0)` and `© Mapterhorn` for the layers you draw, each linked to its page. Where a link isn't possible, print the address: openstreetmap.org/copyright, esa-worldcover.org and mapterhorn.com/attribution.
- **When you pass files on,** changed or not, pass on the credits above for their regions, with the licences' links, the two Copernicus sentences and the notes on what was changed. Add what you changed yourself, and ask whoever gets the files from you to do the same.
- **A database you make from the OpenStreetMap data** and publish must be under the ODbL too.
- Don't suggest that a producer endorses you.
<!-- credits:end -->

## Using the data

The credits above end with what their licences ask of somebody who shows the data or passes it on. These are the exact display strings, as the manifest and `config/sources.json` carry them. They were checked against the live sources on 2026-10-15, and the land cover's on 2026-11-26: the VersaTiles TileJSON files for the `osm`, `landcover-vector` and `elevation` tilesets, the VersaTiles tileset documentation and the `landcover-vectors` README, and Mapterhorn's `attribution.json`.

### OpenStreetMap

Required display text: **© OpenStreetMap contributors**, linking to https://www.openstreetmap.org/copyright. The trails and places archives carry it in their metadata. The SQLite files say it in their `metadata` table, with the address where the database is free: https://github.com/lucavallin/maqs/releases. The trails database adds `© Mapterhorn` for its ascent and descent, then the region's full credits.

### ESA WorldCover 2021

The land cover tiles are ESA WorldCover 2021 with OpenStreetMap's land use burned in (VersaTiles' `landcover-vector`, [ADR 0021](docs/decisions.md)). Because they hold OSM's land use, the tiles are also ODbL, © OpenStreetMap contributors.

Required display text: **© OpenStreetMap contributors** and **ESA WorldCover 2021 (CC BY 4.0)**, as the VersaTiles TileJSON states them.

The land cover archives carry both credits in their metadata as this HTML string:

```html
<a href="https://www.openstreetmap.org/copyright" target="_blank">&copy; OpenStreetMap contributors</a> · <a href="https://esa-worldcover.org/en/data-access">ESA WorldCover 2021</a> (<a href="http://creativecommons.org/licenses/by/4.0/">CC BY 4.0</a>)
```

Basemap archives built before November 2026 were cut from `osm-landcover.versatiles`, which held the land cover inside the basemap and credited it as **CC BY 4.0 ESA WorldCover 2021**. The basemap is OSM alone since, but the manifest keeps the ESA credit on the basemap layer while those older archives can still be installed.

### Mapterhorn

The terrain tiles are the [Mapterhorn](https://mapterhorn.com) build, served by VersaTiles. Required display text: **© Mapterhorn**, linking to https://mapterhorn.com/attribution. The terrain archives carry it in their metadata as:

```html
<a href="https://mapterhorn.com/attribution">© Mapterhorn</a>
```

Mapterhorn itself asks for no credit. The link is what matters: that page credits every producer. Tiles streamed online can show any place in the world, so an app that streams them needs the whole list, not only the producers of the regions above.

### Where the table of height models comes from

- The names of the models are word for word those of Mapterhorn's `attribution.json`. The credits follow it as well, and take the wording a producer's own terms or licence note ask for where there is one.
- Licences and wordings were checked on 2027-01-01. For GLO-30, TINITALY, Trentino, Piedmont, South Tyrol, BEV, geoland.at, Burgenland, swisstopo, Bavaria, Baden-Württemberg, Rhineland-Palatinate, Saarland, Saxony, Saxony-Anhalt, Thuringia, North Rhine-Westphalia, both French models, Wallonia, the Netherlands and Czechia that was at the producer's own page or record. For Aosta Valley, Slovenia and Flanders it was the producer's terms as Mapterhorn's [source catalogue](https://github.com/mapterhorn/mapterhorn/tree/main/source-catalog) keeps them. For Lombardy, Carinthia, Salzburg, Upper Austria, Hesse, the canton of Zürich, Slovakia and Luxembourg only that catalogue and Mapterhorn's list were read.
- The survey years of Slovenia's model come from publications about the survey, not from the agency's page.
- Trentino's model is CC BY 2.5 in Mapterhorn's list. The [Province's record](https://siat.provincia.tn.it/geonetwork/srv/api/records/p_TN:9ea7434a-9f0e-4a50-a813-faaf049ce4fe) of it says CC BY 4.0.
- Bavaria's wording is the one its [questions and answers](https://www.geodaten.bayern.de/odd/m/3/html/faq.html) ask for. Saxony-Anhalt's [open data leaflet](https://www.lvermgeo.sachsen-anhalt.de/de/datei/download/id/26238,501/faltblatt_opendata_md_b.pdf) asks web pages to link "LVermGeo ST" and "dl-de/by-2-0" as the table does. Wallonia's [record](https://metawal.wallonie.be/geonetwork/srv/api/records/a004e570-99d6-4fe5-b83d-49b774409278) asks for that source line and for a note of the changes.
- Thuringia's model is dl-de/by-2-0 in Mapterhorn's list. The state's [record](https://geomis.geoportal-th.de/geonetwork/srv/ger/csw?service=CSW&version=2.0.2&request=GetRecordById&elementSetName=full&outputSchema=http://www.isotc211.org/2005/gmd&id=14418d25-fcd7-4a3f-99a9-e3059a2772af) of its terrain models says CC BY 4.0, with the credit "© GDI-Th".
- For the Netherlands the licence is the one in AHN's records of its [downloads](https://www.nationaalgeoregister.nl/geonetwork/srv/api/records/e68e51b9-9061-4212-b83b-b7e81c2bf059) and of the [AHN5 surface model](https://www.nationaalgeoregister.nl/geonetwork/srv/api/records/bef7439f-833e-4a10-8dc1-c5ad1b5fdd51); no record of the 5 m terrain model itself was found.
- Croatia has no national model in Mapterhorn. Its heights are GLO-30, with the models of Slovenia, Austria and Italy at its edges. Nothing finer is listed for the parts of Hungary, Bosnia and Herzegovina, Serbia and Montenegro in its box.
- The index doesn't say which version of Mapterhorn a VersaTiles copy was made from. Mapterhorn's changelog only adds models up to that index, so an older copy has no producer that is missing here.

**A new region** needs its id in that table, or `maqs check-config` and `pipeline/tests/test_credits.py` fail, and no build starts. It belongs in the row of every model the coverage index names in a tile of zooms 10 to 12 that touches the region's box or the ring of one tile around it; a tile of the index is a JSON object whose keys are Mapterhorn's ids. `glo30` is in every region. A model with no row yet needs one, with its names from `attribution.json` and its wording from the producer's own terms.

## VersaTiles

[VersaTiles](https://versatiles.org) produces and hosts the tiles. Its documentation asks only for the upstream credits above: the Shortbread schema is licensed CC0 and needs no attribution of its own.

## Map assets bundled in the Swift package

`MaqsUI` bundles the files its map needs offline, in `Sources/MaqsUI/MapAssets/`. They are not map data, and the attribution view does not list them. [`Sources/MaqsUI/MapAssets/LICENSES.md`](Sources/MaqsUI/MapAssets/LICENSES.md), which ships in the same folder, has the full licence texts, the releases and their SHA-256s.

- **Glyphs:** Noto Sans, regular and bold, as MapLibre SDF glyph ranges built by VersaTiles (`versatiles-fonts` v3.0.0), under the SIL Open Font License 1.1.
- **Sprite and default styles:** from `versatiles-style` v7.0.1. The sprite and the `muted-terrain` and `muted-dark-terrain` styles the default styles are derived from are CC0 1.0.
