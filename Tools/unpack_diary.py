#!/usr/bin/env python3
"""Read a DIARYAR v1 archive offline. See FORMAT.md for usage and layout."""
import argparse
import base64
from contextlib import nullcontext
from datetime import date, datetime, timedelta, timezone
import getpass
import hashlib
import json
import math
import os
from pathlib import Path
import re
import sys
import tempfile
import unicodedata
from uuid import UUID
import warnings

try:
    from cryptography.exceptions import InvalidTag
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
except ImportError:
    raise SystemExit("请先安装 Python 的 cryptography 包，详见 FORMAT.md。")


CHUNK = 1 << 20
EPOCH = datetime(2001, 1, 1, tzinfo=timezone.utc)
LABELS = {"photo": "照片", "audio": "录音", "drawing": "手绘"}


def require(condition):
    if not condition:
        raise ValueError("invalid archive")


def file_key(header, password):
    require(len(header) == 100 and header[:8] == b"DIARYAR\1"
            and int.from_bytes(header[8:16], "big") == 84 and header[16:24] == b"DIARYBK\1")
    # Old passwords may themselves resemble a grouped key. Try them exactly first.
    candidates = [unicodedata.normalize("NFC", password)]
    code = re.sub(r"[-\s]", "", password).upper()
    if re.fullmatch("[0-9A-F]{32}", code) and code != candidates[0]:
        candidates.append(code)
    for candidate in candidates:
        require(candidate)
        key = hashlib.pbkdf2_hmac("sha256", candidate.encode(), header[24:40], 600000, 32)
        try:
            return AESGCM(AESGCM(key).decrypt(header[40:52], header[52:], header[16:40]))
        except InvalidTag:
            pass
    raise InvalidTag


class Reader:
    def __init__(self, source, password):
        self.stream = source
        self.size = os.fstat(source.fileno()).st_size
        header = source.read(100)
        self.box = file_key(header, password)
        self.binding = hashlib.sha256(header).digest()
        self.index = 0

    def frame(self, length):
        data = self.stream.read(length + 28)
        require(len(data) == length + 28)
        aad = self.binding + self.index.to_bytes(8, "big")
        self.index += 1
        return self.box.decrypt(data[:12], data[12:], aad)

    def number(self):
        return int.from_bytes(self.frame(8), "big")

    def chunks(self):
        remaining = self.number()
        require(0 < remaining <= self.size - self.stream.tell())
        while remaining:
            n = min(remaining, CHUNK)
            yield self.frame(n)
            remaining -= n


def extension(name):
    # Mirror NSString.pathExtension even for a trailing slash or a dotted hidden name.
    stem, _, ext = name.rstrip("/").rsplit("/", 1)[-1].rpartition(".")
    return ext.lower() if stem.strip(".") and re.fullmatch("[a-z0-9]{1,12}", ext.lower()) else "bin"


def uuid_text(raw):
    require(isinstance(raw, str))
    value = str(UUID(raw)).upper()
    require(value == raw.upper())
    return value


def identifier(record, seen):
    value = uuid_text(record["id"])
    require(value not in seen)
    seen.add(value)
    return value


def instant(seconds, offset=0):
    require(type(seconds) in (float, int) and math.isfinite(seconds))
    zone = timezone(timedelta(seconds=offset))
    return (EPOCH + timedelta(seconds=seconds)).astimezone(zone).isoformat()


def literal(text):
    # Only links to the local, generated media paths should be active in Markdown.
    return re.sub(r"([\\\x60*_{}\[\]()<>#+.!|~&-])", r"\\\1", text)


# Only the diary's named inks and validated point sizes may generate inline CSS.
INKS = {"ivory": None, "gold": "#825620", "mist": "#365e80", "celadon": "#316653",
        "apricot": "#984d3a", "silver": "#646269"}
HEADINGS = {"body": "", "title": "## ", "subhead": "### "}


def markers(style, adjacent):
    prefix = HEADINGS[style.get("paragraph", "body")]
    # Markdown emphasis can become literal punctuation at a run boundary.
    # Use explicit tags only where the delimiters could merge or fail to bind.
    marks = [(tag, symbol) for key, tag, symbol in (("strike", "del", "~~"), ("bold", "strong", "**"),
                                                   ("italic", "em", "*")) if style.get(key)]
    if adjacent or (style.get("strike") and len(marks) > 1):
        opening = "".join(f"<{tag}>" for tag, _ in marks)
        closing = "".join(f"</{tag}>" for tag, _ in reversed(marks))
    else:
        opening = "".join(symbol for _, symbol in marks)
        closing = opening[::-1]
    if style.get("underline"):
        opening, closing = "<u>" + opening, closing + "</u>"
    css = []
    color = INKS[style.get("tone", "ivory")]
    if color:
        css.append("color:" + color)
    if "size" in style:
        css.append(f'font-size:{style["size"]:g}pt')
    if css:
        opening = '<span style="' + ";".join(css) + '">' + opening
        closing += "</span>"
    return prefix, opening, closing


def markdown_runs(text, ranges):
    output = []
    previous_mark = False
    for first, end, style in ranges:
        start = first == 0 or text[first - 1] in "\n\r"
        adjacent = (previous_mark or
                    (first > 0 and not text[first - 1].isspace() and unicodedata.category(text[first])[0] in "PS") or
                    (end < len(text) and not text[end].isspace() and unicodedata.category(text[end - 1])[0] in "PS"))
        prefix, opening, closing = markers(style, adjacent)
        previous_mark = closing.endswith(("*", "~")) and not text[end - 1].isspace()
        for line in text[first:end].splitlines(keepends=True):
            body = line.strip()
            if not body:
                output.append(line)
            else:
                begin = line.index(body)
                output.extend((prefix if start else "", line[:begin], opening, literal(body),
                               closing, line[begin + len(body):]))
            start = line.endswith(("\n", "\r"))
    return "".join(output)


def style_ranges(text, styles):
    """Advance once across Unicode scalars. Reject overlap, overflow and split surrogate pairs."""
    require(isinstance(styles, list))
    offset = index = 0

    def position(target):
        nonlocal offset, index
        require(offset <= target <= 2 * len(text))
        while offset < target and index < len(text):
            offset += 2 if ord(text[index]) > 0xffff else 1
            index += 1
        require(offset == target)
        return index

    for style in styles:
        require(isinstance(style, dict))
        start, length = style["start"], style["length"]
        require(type(start) is int and type(length) is int and length > 0)
        require(style.get("paragraph", "body") in HEADINGS and style.get("tone", "ivory") in INKS)
        require(all(type(style.get(key, False)) is bool for key in ("bold", "italic", "underline", "strike", "flush")))
        if "size" in style:
            require(type(style["size"]) in (int, float) and 12 <= style["size"] <= 30)
        prior = index
        first = position(start)
        if first > prior:
            yield prior, first, {}
        yield first, position(start + length), style
    if index < len(text):
        yield index, len(text), {}


RTF_TOKEN = re.compile(r"\\([a-zA-Z]+)(-?\d+)? ?|\\'([0-9a-fA-F]{2})|\\(\r\n|.)|([{}])|([^\\{}\r\n]+)", re.S)


def legacy_inks(source):
    # Map the original iOS dark palette to the same print-safe ink names.
    table = re.search(r"\{\\colortbl([^{}]{0,8192})\}", source)
    colors = {}
    if table:
        palette = {(235, 196, 140): "gold", (181, 214, 240): "mist", (168, 209, 194): "celadon",
                   (230, 171, 153): "apricot", (171, 168, 171): "silver"}
        for i, item in enumerate(table[1].split(";")):
            rgb = re.fullmatch(r"\\red(\d{1,3})\\green(\d{1,3})\\blue(\d{1,3})", item.strip())
            if rgb:
                colors[i] = palette.get(tuple(map(int, rgb.groups())), "ivory")
    return colors


def styled_text(text, data):
    """Compatibility for old Apple RTF. Never render a destination or substitute its text."""
    if not data.startswith(b"{\\rtf1") or len(data) > 4 * CHUNK:
        return literal(text)
    try:
        state, stack, runs = {"uc": 1}, [], []
        fallback = 0
        source = data.decode("ascii")
        inks = legacy_inks(source)
        for token in RTF_TOKEN.finditer(source):
            word, number, byte, symbol, brace, chars = token.groups()
            if brace:
                if brace == "{":
                    require(len(stack) < 64)
                    stack.append(state)
                    state = state.copy()
                else:
                    require(stack)
                    state = stack.pop()
                continue
            require(stack)
            if state.get("skip"):
                continue
            if symbol == "*" or word in ("fonttbl", "colortbl", "stylesheet", "info", "generator"):
                state["skip"] = True
                continue
            if word:
                require(word not in ("bin", "field", "object", "pict") and len(number or "") < 10)
                value = int(number) if number else 1
                if word == "pard":
                    state.update(pard=True, qj=False, fi=0)
                elif word == "plain":
                    state.update(b=False, i=False, strike=False, ul=False, fs=0, cf=0)
                elif word == "ulnone":
                    state["ul"] = False
                elif word in ("uc", "b", "i", "strike", "ul", "fs", "fi", "qj", "cf"):
                    state[word] = value
                elif word == "u":
                    require(-32768 <= value <= 65535 and state["uc"] in (0, 1))
                    chars, fallback = chr(value & 65535), state["uc"]
                elif word in ("par", "line", "tab"):
                    chars = "\t" if word == "tab" else "\n"
                else:
                    continue
            elif byte:
                chars = bytes.fromhex(byte).decode("cp1252")
            elif symbol:
                chars = "\n" if symbol in ("\r", "\r\n", "\n") else symbol
            if not chars:
                continue
            if fallback and word != "u":
                chars, fallback = chars[fallback:], 0
            if not chars:
                continue
            # The app uses justified or indented paragraphs even for large body text.
            heading = state.get("pard") and not (state.get("fi") or state.get("qj"))
            size = state.get("fs", 0) / 2
            role = ("title" if size >= 21 else "subhead") if heading else "body"
            style = dict(paragraph=role, bold=state.get("b"), italic=state.get("i"), strike=state.get("strike"),
                         underline=state.get("ul"), tone=inks.get(state.get("cf"), "ivory"))
            if 12 <= size <= 30 and size != {"body": 15.5, "title": 23, "subhead": 19}[role]:
                style["size"] = size
            if not runs or runs[-1][0] != style:
                require(len(runs) < 65536)
                runs.append((style, []))
            runs[-1][1].append(chars)
        require(not stack)
        position, checked = 0, []
        for style, parts in runs:
            raw = "".join(parts).encode("utf-16-le", "surrogatepass").decode("utf-16-le")
            require(text.startswith(raw, position))
            checked.append((position, position + len(raw), style))
            position += len(raw)
        if position == len(text):
            return markdown_runs(text, checked)
    except ValueError:
        pass
    return literal(text)


def block_text(block, markdown):
    text = block["text"]
    emit = markdown and text.strip()
    if "styles" in block:
        require(block["kind"] == "text" and "rtf" not in block)
        ranges = style_ranges(text, block["styles"])
        if emit:
            return markdown_runs(text, ranges)
        for _ in ranges:
            pass  # Validate the ranges even during a read-only check.
    else:
        rich = base64.b64decode(block["rtf"], validate=True) if "rtf" in block else b""
        if emit:
            return styled_text(text, rich) if rich and block["kind"] == "text" else literal(text)
    return ""


def render(entry, media, *, markdown=True):
    day = date.fromisoformat(entry["day"]).isoformat()
    require(day == entry["day"])
    lines = ["# " + day]
    sealed = entry.get("sealedAt")
    require(not entry["late"] or sealed is not None)
    # Swift encodes dictionaries keyed by UUID as alternating ID/date pairs.
    # Validate the fields a normal restore reads, even though we omit them from journal.json.
    removed = entry["removals"]
    restored = entry.get("restored")
    times = entry.get("fixedAt")
    late_times = entry.get("fixedLateAt")
    require(isinstance(removed, list))
    for changes in (removed, restored, times, late_times):
        if changes is None:
            continue
        require(isinstance(changes, list) and len(changes) % 2 == 0)
        for i in range(0, len(changes), 2):
            uuid_text(changes[i])
            require(type(changes[i + 1]) in (int, float) and math.isfinite(changes[i + 1]))
    fixed = entry.get("fixedIDs")
    if fixed is not None:
        require(isinstance(fixed, list) and type(sealed) in (int, float))
        fixed_set = {uuid_text(value) for value in fixed}
    if times is not None:
        require(fixed is not None and type(sealed) in (int, float))
        require(all(uuid_text(times[i]) in fixed_set and times[i + 1] > sealed for i in range(0, len(times), 2)))
    entry["manualSeal"] = fixed is not None and sealed is not None
    if sealed is not None:
        lines.append(("主动封存" if entry["manualSeal"] else "自动封存") + " · " + instant(sealed))
    for page in ("passages", "late"):
        require(isinstance(entry[page], list))
        seen = set()
        heading = len(lines)
        earlier = False
        for part in entry[page]:
            require(isinstance(part, dict) and "id" in part and "offsetSeconds" in part)
            identifier(part, seen)
            offset = part["offsetSeconds"]
            require(type(offset) is int and abs(offset) <= 64800)
            require(type(part.get("dateOnly", False)) is bool and isinstance(part.get("blocks"), list))
            require(all(isinstance(part.get(k, ""), str) for k in ("place", "city")))
            if "modifiedAt" in part:
                instant(part["modifiedAt"])
            stamp = instant(part.get("beganAt"), offset)
            if page == "late" and part["beganAt"] <= sealed:
                earlier = True
            part["localTime"] = stamp[:10] if part.get("dateOnly") else stamp
            nonempty = False
            for block in part["blocks"]:
                identifier(block, seen)
                kind, text, items = block["kind"], block["text"], block["assets"]
                require(isinstance(text, str) and isinstance(items, list))
                require(kind in (*LABELS, "text") and (kind == "text") == (not items))
                for item in items:
                    uid = identifier(item, seen)
                    require(all(type(item[k]) is int and item[k] >= 0 for k in ("width", "height")))
                    require(type(item["duration"]) in (int, float) and math.isfinite(item["duration"])
                            and item["duration"] >= 0 and isinstance(item["waveform"], list)
                            and all(type(x) in (int, float) and math.isfinite(x) for x in item["waveform"]))
                    suffix = extension(item["name"])
                    leaf = uid + "." + suffix
                    require(media.setdefault(uid, leaf) == leaf)
                    item["path"] = "media/" + leaf
                    if markdown:
                        prefix = "!" if kind in ("photo", "drawing") else ""
                        lines.append(f'{prefix}[{LABELS[kind]}]({item["path"]})')
                        if prefix and suffix not in ("jpg", "jpeg", "png", "gif", "webp"):
                            lines.append(f'[打开原件]({item["path"]})')
                formatted = block_text(block, markdown)
                if formatted:
                    lines.append(formatted)
                nonempty |= bool(items or text.strip())
            require(nonempty)
            location = [] if part.get("dateOnly") or not part.get("city") else [part["city"], part.get("place")]
            lines.append("　".join([part["localTime"]] + [literal(x) for x in location if x]))
        if page == "late" and entry[page]:
            lines.insert(heading, "## 另存的落笔" if earlier else "## 封存后")
    drafts = entry.pop("unsealedLate", None)
    if late_times is not None or drafts is not None:
        require(fixed is not None and type(sealed) in (int, float))
        late_ids = {uuid_text(part["id"]) for part in entry["late"]}
        late_times = late_times or []
        require(all(uuid_text(late_times[i]) in late_ids and late_times[i + 1] >= sealed
                    for i in range(0, len(late_times), 2)))
        if drafts is not None:
            require(isinstance(drafts, list))
            allowed = late_ids - {uuid_text(value) for value in late_times[::2]}
            require(all(uuid_text(value) in allowed for value in drafts))
    # Keep the exact reference-date numbers, style ranges and legacy RTF.
    for key in ("fixedIDs", "fixedAt", "fixedLateAt", "removals", "restored"):
        entry.pop(key, None)
    return day, "\n\n".join(lines) + "\n"


def read(source, password, folder, manifest):
    reader = Reader(source, password)
    media, days = {}, set()
    count = reader.number()
    require(count <= reader.size // 36)
    if manifest:
        manifest.write('{"version":1,"days":[')
    for index in range(count):
        entry = json.loads(b"".join(reader.chunks()).decode("utf-8"))
        day, text = render(entry, media, markdown=folder is not None)
        require(day not in days)
        days.add(day)
        if folder:
            (folder / (day + ".md")).write_text(text, encoding="utf-8")
        if manifest:
            if index:
                manifest.write(",\n")
            json.dump(entry, manifest, allow_nan=False, ensure_ascii=False, separators=(",", ":"))
        del entry, text
    if manifest:
        manifest.write("]}\n")
    if folder and media:
        (folder / "media").mkdir()
    for leaf in sorted(media.values()):
        with ((folder / "media" / leaf).open("xb") if folder else nullcontext()) as output:
            for chunk in reader.chunks():
                if output:
                    output.write(chunk)
    require(reader.frame(8) == b"finished" and not source.read(1))
    return count, len(media)


def unpack(path, password, output=None, include_json=False):
    with Path(path).open("rb") as source:
        if output is None:
            return read(source, password, None, None)
        dest = Path(output).absolute()
        if os.path.lexists(dest):
            raise FileExistsError
        with tempfile.TemporaryDirectory(dir=dest.parent, prefix=".diary-") as temp:
            stage = Path(temp) / "files"
            stage.mkdir(mode=0o700)
            with ((stage / "journal.json").open("x", encoding="utf-8") if include_json else nullcontext()) as manifest:
                result = read(source, password, stage, manifest)
            if os.path.lexists(dest):
                raise FileExistsError
            stage.rename(dest)
            return result


def main():
    parser = argparse.ArgumentParser(description="离线验证 .diary，指定新目录时另存可读副本。")
    parser.add_argument("archive", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--verify", action="store_true", help="只验证，不写入文件（默认）")
    mode.add_argument("--output", type=Path, help="尚不存在的输出目录，内容为明文")
    parser.add_argument("--json", action="store_true", help="同时导出 journal.json")
    args = parser.parse_args()
    if args.json and not args.output:
        parser.error("--json 需要 --output")
    try:
        warnings.simplefilter("error", getpass.GetPassWarning)
        password = getpass.getpass("恢复密钥或旧版备份密码（输入时不显示） ")
        days, count = unpack(args.archive, password, args.output, args.json)
        print(f"验证通过，共 {days} 天，{count} 个原始附件。" + ("已导出明文。" if args.output else ""))
        return 0
    except (getpass.GetPassWarning, EOFError, KeyboardInterrupt):
        reason = "已中止，请在能隐藏输入的终端中运行。"
    except FileExistsError:
        reason = "目录已存在，请指定新目录。"
    except OSError:
        reason = "无法读写文件，请检查路径、权限和可用空间。"
    except (InvalidTag, ValueError, KeyError, TypeError, AttributeError, OverflowError, RecursionError):
        reason = "密钥或原密码有误，或备份不完整、格式不受支持。"
    print(reason, file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
