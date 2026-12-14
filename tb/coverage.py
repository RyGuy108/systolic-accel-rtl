"""A small functional-coverage collector: named bins, hit counts, a text report."""

from __future__ import annotations

from collections import OrderedDict


class Coverage:
    def __init__(self, name: str):
        self.name = name
        self.groups: "OrderedDict[str, OrderedDict[str, int]]" = OrderedDict()
        self.descriptions: dict[tuple[str, str], str] = {}

    def bin(self, group: str, name: str, description: str = "") -> None:
        self.groups.setdefault(group, OrderedDict())[name] = 0
        self.descriptions[(group, name)] = description

    def hit(self, group: str, name: str) -> None:
        bins = self.groups[group]
        if name not in bins:
            raise KeyError(f"unknown bin {group}.{name}")
        bins[name] += 1

    def missed(self) -> list[str]:
        return [f"{g}.{b}" for g, bins in self.groups.items() for b, n in bins.items() if n == 0]

    def report(self) -> str:
        total = sum(len(b) for b in self.groups.values())
        hit = total - len(self.missed())
        lines = [f"Functional coverage: {self.name}", f"{hit}/{total} bins hit ({100 * hit / total:.0f}%)", ""]
        for group, bins in self.groups.items():
            lines.append(f"{group}")
            for name, count in bins.items():
                mark = " " if count else "!"
                desc = self.descriptions[(group, name)]
                lines.append(f"  {mark} {name:28} {count:6}   {desc}")
            lines.append("")
        return "\n".join(lines)
