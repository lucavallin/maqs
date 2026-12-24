"""Tiny OSM PBF files for tests, written with pyosmium. Objects are written in the order
osmium expects: nodes, ways, relations, each by ascending id."""

from __future__ import annotations

from pathlib import Path

import osmium
import osmium.osm.mutable as mutable

Coord = tuple[float, float]


def write_osm(
    path: Path,
    nodes: dict[int, Coord],
    ways: dict[int, tuple[list[int], dict[str, str]]],
    relations: dict[int, tuple[list[tuple[str, int, str]], dict[str, str]]],
    *,
    timestamp: str | None = None,
) -> Path:
    """Write the objects to `path`; `timestamp` is the replication header Geofabrik sets."""
    header = osmium.io.Header()
    if timestamp is not None:
        header.set("osmosis_replication_timestamp", timestamp)
    with osmium.SimpleWriter(str(path), overwrite=True, header=header) as writer:
        for nid in sorted(nodes):
            writer.add_node(mutable.Node(id=nid, location=nodes[nid]))
        for wid in sorted(ways):
            node_ids, tags = ways[wid]
            writer.add_way(mutable.Way(id=wid, nodes=node_ids, tags=tags))
        for rid in sorted(relations):
            members, tags = relations[rid]
            writer.add_relation(mutable.Relation(id=rid, members=members, tags=tags))
    return path


class OsmMap:
    """Administrative areas and coastlines drawn from points, for `write_osm`.

    A point is one node wherever it is used, and the edge between two points is one way, so two
    areas that name the same edge share it, as neighbours do in OpenStreetMap.
    """

    def __init__(self) -> None:
        self._nodes: dict[Coord, int] = {}
        self._edges: dict[frozenset[int], int] = {}
        self._ways: dict[int, tuple[list[int], dict[str, str]]] = {}
        self._relations: dict[int, tuple[list[tuple[str, int, str]], dict[str, str]]] = {}
        self._dropped: set[int] = set()

    def _node(self, point: Coord) -> int:
        return self._nodes.setdefault(point, len(self._nodes) + 1)

    def _edge(self, a: Coord, b: Coord) -> int:
        nodes = [self._node(a), self._node(b)]
        way = self._edges.setdefault(frozenset(nodes), len(self._ways) + 1)
        self._ways.setdefault(way, (nodes, {}))
        return way

    def area(
        self,
        relation_id: int,
        *rings: list[Coord],
        level: int = 8,
        inner: tuple[list[Coord], ...] = (),
        closed: bool = True,
        **tags: str,
    ) -> None:
        """A relation of `admin_level` `level` with these outer and inner rings, each written
        without repeating its first point; `closed=False` leaves out each ring's last edge."""
        members = [
            ("w", self._edge(a, b), role)
            for role, drawn in (("outer", rings), ("inner", inner))
            for ring in drawn
            for a, b in zip(ring, [*ring[1:], *([ring[0]] if closed else [])], strict=closed)
        ]
        base = {"type": "boundary", "boundary": "administrative", "admin_level": str(level)}
        named = {"name": f"Area {relation_id}"}
        self._relations[relation_id] = (members, {**base, **named, **tags})

    def coast(self, *points: Coord) -> None:
        """A coastline way through the points, land on its left. An edge that is a border too
        stays a way of its own, over the same nodes."""
        way = len(self._ways) + 1
        self._ways[way] = ([self._node(p) for p in points], {"natural": "coastline"})

    def water(self, *points: Coord) -> None:
        """The shore of a lake: a closed `natural=water` way."""
        way = len(self._ways) + 1
        self._ways[way] = ([self._node(p) for p in points], {"natural": "water"})

    def drop_edge(self, a: Coord, b: Coord) -> None:
        """Leave the way of this edge out of the file, as an extract does beyond its border."""
        self._dropped.add(self._edge(a, b))

    def write(self, path: Path, *, timestamp: str | None = None) -> Path:
        """Write everything drawn so far."""
        nodes = {node: point for point, node in self._nodes.items()}
        ways = {way: data for way, data in self._ways.items() if way not in self._dropped}
        return write_osm(path, nodes, ways, self._relations, timestamp=timestamp)


def rectangle(west: float, south: float, east: float, north: float) -> list[Coord]:
    """The four corners, anticlockwise from the south-west, without the closing point."""
    return [(west, south), (east, south), (east, north), (west, north)]
