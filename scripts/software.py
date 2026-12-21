#!/usr/bin/env python3
"""解析 config/software.conf，按发行版与工作流选择输出软件列表和包清单。

用法示例：
  software.py --distro debian --selection default --shell
  software.py --distro arch --selection all --shell
  software.py --distro ubuntu --selection default,cockpit,samba --shell
  software.py --distro debian --markdown
  software.py --check

选择规则：
  default / core / 空 → 清单里 默认=yes 的核心软件
  all                 → 全部软件（核心 + 所有可选）
  其它逗号/空格分隔   → 核心 + 点名的可选软件（可混写 default/core）
"""
from __future__ import annotations

import argparse
import os
import shlex
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MANIFEST = os.path.join(REPO, "config", "software.conf")
DISTROS = ("debian", "ubuntu", "arch")


def fail(msg: str) -> "NoReturn":
    print(f"::error::{msg}", file=sys.stderr)
    raise SystemExit(1)


def parse_manifest(path: str = MANIFEST) -> list[dict]:
    rows: list[dict] = []
    seen: set[str] = set()
    with open(path, encoding="utf-8") as f:
        for lineno, raw in enumerate(f, 1):
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            cols = [c.strip() for c in line.split("|")]
            if len(cols) != 8:
                fail(f"software.conf:{lineno} 需要 8 列（id|默认|分类|名称|Debian|Ubuntu|Arch|说明），实际 {len(cols)} 列")
            sid, default, group, name, pkg_deb, pkg_ubu, pkg_arch, desc = cols
            if not sid or any(c.isspace() for c in sid):
                fail(f"software.conf:{lineno} id 非法：{sid!r}")
            if sid in seen:
                fail(f"software.conf:{lineno} id 重复：{sid}")
            if default not in ("yes", "no"):
                fail(f"software.conf:{lineno} {sid} 默认列只能是 yes/no：{default!r}")
            if pkg_ubu == "=":
                pkg_ubu = pkg_deb
            pkgs = {
                "debian": [] if pkg_deb in ("", "—", "-") else [p.strip() for p in pkg_deb.split(",") if p.strip()],
                "ubuntu": [] if pkg_ubu in ("", "—", "-") else [p.strip() for p in pkg_ubu.split(",") if p.strip()],
                "arch": [] if pkg_arch in ("", "—", "-") else [p.strip() for p in pkg_arch.replace(",", " ").split() if p.strip()],
            }
            seen.add(sid)
            rows.append({
                "id": sid, "default": default == "yes", "group": group, "name": name,
                "pkgs": pkgs, "desc": desc,
            })
    if not rows:
        fail("software.conf 为空")
    if not any(r["default"] for r in rows):
        fail("software.conf 里没有任何默认软件")
    return rows


def select(rows: list[dict], selection: str) -> list[dict]:
    by_id = {r["id"]: r for r in rows}
    core = [r for r in rows if r["default"]]
    text = (selection or "").strip()
    if text in ("", "default", "core"):
        return list(core)
    if text == "all":
        return list(rows)
    chosen: list[dict] = []
    seen: set[str] = set()
    for tok in [t for t in text.replace(",", " ").split() if t]:
        if tok in ("default", "core"):
            ids = [r["id"] for r in core]
        elif tok == "all":
            ids = [r["id"] for r in rows]
        elif tok in by_id:
            ids = [tok]
        else:
            opts = ", ".join(r["id"] for r in rows if not r["default"])
            fail(f"未知软件 ID：{tok}（可选：{opts}；或 default / all；详见 README.md）")
        for i in ids:
            if i not in seen:
                seen.add(i)
                chosen.append(by_id[i])
    return [r for r in rows if r["id"] in seen]


def packages(selected: list[dict], distro: str) -> list[str]:
    out: list[str] = []
    seen: set[str] = set()
    for r in selected:
        for p in r["pkgs"][distro]:
            if p not in seen:
                seen.add(p)
                out.append(p)
    return out


def markdown(rows: list[dict]) -> str:
    def pkgs(items: list[str]) -> str:
        return ", ".join(f"`{x}`" for x in items) if items else "—（静态二进制/脚本）"

    lines = [
        "| ID | 默认 | 分类 | 软件 | Debian / Ubuntu 包 | Arch 包 | 说明 |",
        "| --- | --- | --- | --- | --- | --- | --- |",
    ]
    for r in rows:
        deb = pkgs(r["pkgs"]["debian"])
        if r["pkgs"]["ubuntu"] != r["pkgs"]["debian"]:
            deb = f"Debian: {deb}<br>Ubuntu: {pkgs(r['pkgs']['ubuntu'])}"
        arch = pkgs(r["pkgs"]["arch"])
        lines.append(
            f"| `{r['id']}` | {'是（核心）' if r['default'] else '否（可选）'} | {r['group']} | {r['name']} | {deb} | {arch} | {r['desc']} |"
        )
    return "\n".join(lines)


def main() -> int:
    ap = argparse.ArgumentParser(description="MSM8916 固件软件清单解析")
    ap.add_argument("--distro", choices=DISTROS, default="debian")
    ap.add_argument("--selection", default="default", help="default | all | 逗号分隔的软件 ID")
    ap.add_argument("--shell", action="store_true", help="输出可 eval 的 shell 变量")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--markdown", action="store_true", help="输出 README 用 Markdown 表格")
    ap.add_argument("--check", action="store_true", help="只校验清单格式")
    args = ap.parse_args()

    rows = parse_manifest()
    if args.check:
        for d in DISTROS:
            print(f"{d}: {len(rows)} 个软件，默认 {sum(1 for r in rows if r['default'])} 个，"
                  f"默认包 {len(packages([r for r in rows if r['default']], d))} 个，全部包 {len(packages(rows, d))} 个")
        return 0
    if args.markdown:
        print(markdown(rows))
        return 0

    selected = select(rows, args.selection)
    pkgs = packages(selected, args.distro)
    ids = [r["id"] for r in selected]

    if args.json:
        import json
        print(json.dumps({
            "distro": args.distro, "selection": args.selection,
            "ids": ids, "packages": pkgs,
            "software": [{"id": r["id"], "name": r["name"], "default": r["default"]} for r in selected],
        }, ensure_ascii=False, indent=2))
        return 0

    if args.shell:
        # 包名/ID 只含安全字符，仍用 shlex.quote 防意外
        print(f"SOFTWARE_IDS={shlex.quote(' '.join(ids))}")
        print(f"SOFTWARE_PKGS={shlex.quote(','.join(pkgs))}")
        print(f"SOFTWARE_NAMES={shlex.quote('、'.join(r['name'] for r in selected))}")
        print(f"SOFTWARE_COUNT={len(ids)}")
        return 0

    print(f"软件选择（{args.distro}，{args.selection}）：{', '.join(ids)}")
    print(f"包（{len(pkgs)} 个）：{' '.join(pkgs)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
