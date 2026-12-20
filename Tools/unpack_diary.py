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


RTF_TOKEN = re.compile(r"\\([a-zA-Z]+)(-?\d+)? ?|\\'([0-9a-fA-F]{2})|\\(\r\n|.)|([{}])|([^\\{}\r\n]+)", re.S)


def styled_text(text, data):
    """Read only the inline styles emitted by JournalTypography. Never render an RTF destination."""
    if not data.startswith(b"{\\rtf1") or len(data) > 4 * CHUNK:
        return literal(text)
    try:
        state, stack, runs = {"uc": 1}, [], []
        fallback = 0
        for token in RTF_TOKEN.finditer(data.decode("ascii")):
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
                    state.update(b=False, i=False, strike=False, fs=0)
                elif word in ("uc", "b", "i", "strike", "fs", "fi", "qj"):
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
            prefix = {46: "## ", 38: "### "}.get(state.get("fs"), "") if heading else ""
            mark = ("~~" if state.get("strike") else "") + ("**" if state.get("b") else "") + ("*" if state.get("i") else "")
            if not runs or runs[-1][:2] != (prefix, mark):
                require(len(runs) < 65536)
                runs.append((prefix, mark, []))
            runs[-1][2].append(chars)
        require(not stack)
        original, output = [], []
        start = True
        for prefix, mark, parts in runs:
            raw = "".join(parts).encode("utf-16-le", "surrogatepass").decode("utf-16-le")
            original.append(raw)
            for line in raw.splitlines(keepends=True):
                body = line.strip()
                if not body:
                    output.append(line)
                else:
                    begin = line.index(body)
                    output.extend((prefix if start else "", line[:begin], mark, literal(body),
                                   mark[::-1], line[begin + len(body):]))
                start = line.endswith("\n")
        if "".join(original) == text:
            return "".join(output)
    except ValueError:
        pass
    return literal(text)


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
    for changes in (removed, [] if restored is None else restored):
        require(isinstance(changes, list) and len(changes) % 2 == 0)
        for i in range(0, len(changes), 2):
            uuid_text(changes[i])
            require(type(changes[i + 1]) in (int, float) and math.isfinite(changes[i + 1]))
    fixed = entry.get("fixedIDs")
    if fixed is not None:
        require(isinstance(fixed, list))
        for value in fixed:
            uuid_text(value)
    entry["manualSeal"] = fixed is not None and sealed is not None
    if sealed is not None:
        lines.append(("主动封存" if entry["manualSeal"] else "自动封存") + " · " + instant(sealed))
    for page in ("passages", "late"):
        require(isinstance(entry[page], list))
        seen = set()
        if page == "late" and entry[page]:
            earlier = any(p["beganAt"] <= sealed for p in entry[page])
            lines.append("## 另存的落笔" if earlier else "## 封存后")
        for part in entry[page]:
            identifier(part, seen)
            offset = part["offsetSeconds"]
            require(type(offset) is int and abs(offset) <= 64800)
            require(type(part.get("dateOnly", False)) is bool and isinstance(part["blocks"], list))
            require(all(isinstance(part.get(k, ""), str) for k in ("place", "city")))
            if "modifiedAt" in part:
                instant(part["modifiedAt"])
            stamp = instant(part["beganAt"], offset)
            part["localTime"] = stamp[:10] if part.get("dateOnly") else stamp
            nonempty = False
            for block in part["blocks"]:
                identifier(block, seen)
                kind, text, items = block["kind"], block["text"], block["assets"]
                require(isinstance(text, str) and isinstance(items, list))
                require(kind in (*LABELS, "text") and (kind == "text") == (not items))
                rich = base64.b64decode(block["rtf"], validate=True) if "rtf" in block else b""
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
                if markdown and text.strip():
                    lines.append(styled_text(text, rich) if kind == "text" else literal(text))
                nonempty |= bool(items or text.strip())
            require(nonempty)
            lines.append("　".join([part["localTime"]] + [literal(x) for x in
                                  (part.get("city"), part.get("place")) if x]))
    # Keep the exact reference-date numbers and RTF. Omit sync bookkeeping.
    for key in ("fixedIDs", "removals", "restored"):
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
