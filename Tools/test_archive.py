"""Swift writes real DIARYAR fixtures on macOS. The portable reader runs without Swift."""
import base64
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

from domain import ARCHIVE_SOURCES, compile_domain
from unpack_diary import InvalidTag, block_text, extension as media_extension, literal, render, styled_text, unpack

ROOT = Path(__file__).resolve().parents[1]

WRITER = r"""
import Foundation
import CryptoKit
import DiaryDomain
@main struct CompatibilityFixture {
    static func main() throws {
        let folder=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let output=folder.appending(path:"sample.diary")
        let vault=MediaVault(directory:folder.appending(path:"Source"),session:VaultSession(SymmetricKey(size:.bits256)))
        let photo=MediaFile(id:UUID(uuidString:"22222222-2222-4222-8222-222222222222")!,name:"../../只用扩展名.JPEG",width:2,height:1)
        let sketch=MediaFile(name:"手绘.png",width:1,height:1)
        let clip=MediaFile(id:UUID(uuidString:"11111111-1111-4111-8111-111111111111")!,name:"语音.m4a",duration:1.0,waveform:[0.25,0.75])
        let t=Date(timeIntervalSince1970:1796130000.25)
        let photoBlock=DiaryBlock(kind:.photo,text:"图注🌥",assets:[photo])
        let first=Passage(beganAt:t,offsetSeconds:28800,city:"样本城市",place:"书桌",blocks:[DiaryBlock(text:"大字与小字",legacyRTF:Data(repeating:61,count:820000)),photoBlock,DiaryBlock(kind:.drawing,assets:[sketch])])
        var a=JournalEntry(day:Day("2026-12-01")!,passages:[first],removals:[UUID():t])
        a.seal(at:t.addingTimeInterval(200))
        var secondary=JournalEntry(day:a.day,removals:[UUID():t])
        secondary.seal(at:t.addingTimeInterval(220))
        a=a.merging(secondary)
        let audio=Passage(beganAt:t.addingTimeInterval(300),blocks:[DiaryBlock(kind:.audio,assets:[clip])])
        var later=JournalEntry(day:a.day,passages:[audio])
        later.seal(at:t.addingTimeInterval(400))
        a=a.merging(later)
        precondition(a.fixedLateAt?[audio.id] == later.sealedAt)
        let draft=Passage(beganAt:t.addingTimeInterval(500),blocks:[DiaryBlock(text:"稍后写的草稿")])
        a=a.merging(JournalEntry(day:a.day,passages:[draft]))
        precondition(a.unsealedLate == [draft.id])
        let rich=DiaryBlock(text:"窗外",legacyRTF:Data(#"{\rtf1\ansi\pard\fs38\b\uc0\u31383 \u22806 }"#.utf8))
        let styled=DiaryBlock(text:"晨光\n🌙雨 e\u{301} 晚风",styles:[
            TextRun(start:0,length:3,paragraph:.title,size:20,bold:true),
            TextRun(start:5,length:1,size:18,tone:.gold,underline:true),
            TextRun(start:7,length:2,italic:true),
            TextRun(start:10,length:2,strike:true,flush:true)])
        let b=JournalEntry(day:Day("2026-12-02")!,passages:[Passage(beganAt:t.addingTimeInterval(86400),dateOnly:true,city:"样本城市",place:"书桌",blocks:[photoBlock,rich,styled])])
        let rows=[a,b]
        try vault.save(Data(repeating:0xF3,count:2*1024*1024+17),as:photo)
        try vault.save(Data([137,80,78,71]),as:sketch)
        try vault.save(Data([0x31,0x32,0x33]),as:clip)
        let label="归档样本-Cafe\u{301}"
        try DiaryBackup.write(count:rows.count,media:vault,password:label,to:output){ rows[$0] }
        let code = "A123B456C789D012E345F67890123456"
        try DiaryBackup.write(count:1,media:vault,password:code,to:folder.appending(path:"key.diary")) { _ in b }
    }
}
"""


class Interop(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        scratch = tempfile.TemporaryDirectory()
        cls.addClassCleanup(scratch.cleanup)
        cls.root = Path(scratch.name)
        writer = cls.root / "Writer.swift"
        writer.write_text(WRITER, encoding="utf-8")
        exe = cls.root / "write"
        files = [ROOT / name for name in ARCHIVE_SOURCES]
        cmd = ["xcrun", "--sdk", "macosx"]
        sdk = subprocess.check_output(cmd + ["--show-sdk-path"], text=True).strip()
        swiftc = cmd + ["swiftc", "-sdk", sdk, "-swift-version", "6", "-parse-as-library",
                        "-module-cache-path", cls.root / "modules"]
        domain = compile_domain(ROOT, cls.root, swiftc)
        subprocess.run([*swiftc, "-I", cls.root, *files, writer, domain, "-o", exe], check=True)
        subprocess.run([exe, cls.root], check=True)
        cls.sample = cls.root / "sample.diary"
        cls.password = "归档样本-Café"

    def test_plaintext_and_structured_data(self):
        out = self.root / "result"
        self.assertEqual(unpack(self.sample, self.password, out, True), (2, 3))
        a, b = json.loads((out / "journal.json").read_bytes())["days"]
        p = a["passages"][0]
        self.assertEqual(p["localTime"], "2026-12-01T21:00:00.250000+08:00")
        self.assertEqual(b["passages"][0]["localTime"], "2026-12-02")
        self.assertEqual(b["passages"][0]["city"], "样本城市")
        self.assertEqual(b["passages"][0]["place"], "书桌")
        self.assertTrue(a["manualSeal"])
        self.assertFalse(b["manualSeal"])
        self.assertTrue({"fixedIDs", "fixedAt", "fixedLateAt", "unsealedLate", "removals", "restored"}.isdisjoint(a))
        self.assertEqual(a["late"][1]["blocks"][0]["text"], "稍后写的草稿")
        self.assertEqual(a["late"][0]["blocks"][0]["kind"], "audio")
        self.assertEqual(base64.b64decode(p["blocks"][0]["rtf"]), b"=" * 820000)
        self.assertEqual(p["blocks"][1], b["passages"][0]["blocks"][0])
        md = (out / "2026-12-01.md").read_text(encoding="utf-8")
        second = (out / "2026-12-02.md").read_text(encoding="utf-8")
        self.assertNotIn("样本城市", second)
        self.assertNotIn("书桌", second)
        self.assertIn("### **窗外**", second)
        self.assertIn('## <span style="font-size:20pt">**晨光**</span>\n'
                      '🌙<span style="color:#825620;font-size:18pt"><u>雨</u></span> *e\u0301* ~~晚风~~', second)
        styled = b["passages"][0]["blocks"][2]
        self.assertNotIn("rtf", styled)
        self.assertEqual(styled["text"], "晨光\n🌙雨 e\u0301 晚风")
        self.assertEqual(styled["styles"][1], dict(start=5, length=1, size=18, tone="gold", underline=True))
        self.assertTrue(styled["styles"][-1]["flush"])
        for word in ["大字与小字", "图注🌥", "书桌", "样本城市", "封存后", "主动封存"]:
            self.assertIn(word, md)
        self.assertEqual(len(list((out / "media").iterdir())), 3)
        photo = p["blocks"][1]["assets"][0]["path"]
        sketch = p["blocks"][2]["assets"][0]["path"]
        clip = a["late"][0]["blocks"][0]["assets"][0]["path"]
        self.assertIn(f"![照片]({photo})\n\n图注🌥", md)
        self.assertIn(f"![手绘]({sketch})", md)
        self.assertIn(f"[录音]({clip})", md)
        self.assertNotIn("![录音]", md)
        self.assertEqual((out / sketch).read_bytes(), bytes([137, 80, 78, 71]))
        self.assertEqual((out / p["blocks"][1]["assets"][0]["path"]).read_bytes(), b"\xf3" * (2097152 + 17))
        self.assertEqual((out / a["late"][0]["blocks"][0]["assets"][0]["path"]).read_bytes(), b"123")
        self.assertNotIn("[打开原件]", md)
        b["passages"][0]["blocks"][0]["assets"][0]["name"] = "山间.HEIC"
        _, heic = render({**b, "removals": []}, {})
        raw = photo.rsplit(".", 1)[0] + ".heic"
        self.assertIn(f"![照片]({raw})\n\n[打开原件]({raw})", heic)
        with self.assertRaises(FileExistsError):
            unpack(self.sample, self.password, out)

    def test_read_only_and_grouped_key(self):
        before = set(self.root.iterdir())
        self.assertEqual(unpack(self.sample, self.password), (2, 3))
        self.assertEqual(unpack(self.root / "key.diary", "a123-b456 c789 d012 e345 f678 9012 3456"), (1, 1))
        self.assertEqual(before, set(self.root.iterdir()))

    def test_ios_rich_text_and_safe_fallback(self):
        # Control words from the old iOS 26.3 writer. Colour,
        # tab and font tables are abbreviated; the UTF-16 runs are unaltered.
        rtf = (br"{\rtf1\ansi{\fonttbl\f0\fnil .SFUI-Regular;}{\*\expandedcolortbl;}"
               br"\pard\sl717\sa224\pardirnatural\f0\fs46 \uc0\u26631 \u39064 " + b"\\\n"
               br"\pard\sl592\sa224\pardirnatural\fs38 \uc0\u23567 \u26631 \u39064 " + b"\\\n"
               br"\pard\fi660\qj\fs31 \uc0\u27491 \u25991 \u19982 \f1\b \uc0\u21152 \u31895 "
               br"\f0\b0  \uc0\u21644  \f2\i \uc0\u26012 \u20307 \f0\i0  \uc0\u21450  "
               br"\strike \strikec2 \uc0\u21024 \u38500 \strike0\striked0  \uc0\u55357 \u56832 }")
        text = "标题\n小标题\n正文与加粗 和 斜体 及 删除 😀"
        self.assertEqual(styled_text(text, rtf), "## 标题\n### 小标题\n正文与**加粗** 和 *斜体* 及 ~~删除~~ 😀")
        self.assertEqual(styled_text("Large", br"{\rtf1\pard\qj\fs46 Large}"),
                         '<span style="font-size:23pt">Large</span>')
        old = (br"{\rtf1\ansi{\colortbl;\red255\green255\blue255;\red237\green235\blue227;"
               br"\red235\green196\blue140;}\pard\fi660\qj\fs36 \cf3 \ul \ulc3 \uc0\u28129 \u37329 "
               br"\fs31 \cf2 \ulnone \uc0\u26376 \u30333 }")
        self.assertEqual(styled_text("淡金月白", old),
                         '<span style="color:#825620;font-size:18pt"><u>淡金</u></span>月白')
        self.assertEqual(styled_text("月白淡金", old), "月白淡金")
        self.assertEqual(styled_text("大😀", br"{\rtf1\b\uc1\u22823?\u-10179?\u-8704?}"), "**大😀**")
        self.assertEqual(styled_text("a&b", br"{\rtf1 a{\b &}b}"), r"a<strong>\&</strong>b")
        unsafe = "原文 [到这里](file) <tag>"
        for content in [rtf, rtf[:-1], br"{\rtf1{\field secret}}", br"{\rtf1\u5000000}",
                        br"{\rtf1\b\bin42}", br"{\rtf1\ansi" + b"{" * 80]:
            self.assertEqual(styled_text(unsafe, content), literal(unsafe))

    def test_adjacent_styles_and_literal_punctuation(self):
        block = dict(kind="text", text="今，明晴 [x](url)<u>", styles=[
            dict(start=0, length=2, bold=True), dict(start=2, length=1, italic=True),
            dict(start=3, length=1, bold=True, strike=True)])
        self.assertEqual(block_text(block, True),
                         r"<strong>今，</strong>*明*<del><strong>晴</strong></del> \[x\]\(url\)\<u\>")

    def test_style_ranges_are_checked_before_export_and_during_verification(self):
        item = dict(kind="text", id="11111111-1111-4111-8111-111111111111", text="🌙月", assets=[])
        part = dict(id="22222222-2222-4222-8222-222222222222", beganAt=1, offsetSeconds=0, blocks=[item])
        entry = dict(day="2026-12-01", passages=[part], late=[], removals=[])
        first = dict(start=0, length=2, bold=True)
        for styles in [[dict(start=0, length=1)], [dict(start=1, length=2)], [first, first],
                       [dict(start=2, length=0)], [dict(start=-1, length=1)], [dict(start=0, length=4)],
                       [dict(first, size=31)], [dict(first, size="12;color:red")],
                       [dict(first, underline=1)], [dict(first, tone='gold"><script>')]]:
            item["styles"] = styles
            for markdown in (False, True):
                with self.assertRaises(ValueError):
                    render(entry, {}, markdown=markdown)

    def test_invalid_entry_metadata(self):
        entry = dict(day="2026-12-01", passages=[], late=[], removals=[])
        item = "0D2F2344-A2C4-41D1-89FD-9FB2187526D7"
        for declared, timed in [(item.lower(), item), (item, item.lower())]:
            render(dict(entry, fixedIDs=[declared], fixedAt=[timed, 20], sealedAt=10), {})
        for change in [dict(sealedAt=10, late=[None]), dict(sealedAt=10, late=[{}]),
                       dict(sealedAt=10, late=[dict(id=item, offsetSeconds=0, blocks=[], beganAt="oops")]),
                       dict(day="2026-02-30"), dict(day="../../other"), dict(removals=[1]),
                       dict(restored=["invalid", 1]), dict(fixedIDs=["bad"]), dict(fixedAt=[1]),
                       dict(fixedIDs=[item]), dict(fixedAt=[], sealedAt=10), dict(late=[{}]),
                       dict(fixedIDs=[], fixedAt=[item, 20], sealedAt=10),
                       dict(fixedIDs=[], unsealedLate=[item], sealedAt=10), dict(unsealedLate=[]),
                       dict(fixedIDs=[], fixedLateAt=[item, 20], sealedAt=10), dict(fixedLateAt=[item]),
                       dict(fixedIDs=[item], fixedAt=[item, 9], sealedAt=10)]:
            with self.assertRaises(ValueError):
                render({**entry, **change}, {})

    def test_only_the_extension_can_influence_a_media_path(self):
        for name, result in [("../../目录/原图.JPEG/", "jpeg"), ("..png", "bin"), ("a.M4A", "m4a"),
                             ("a.画", "bin"), ("a.1234567890123", "bin"), ("file.jpg/../../", "bin")]:
            self.assertEqual(media_extension(name), result)

    def test_failed_export_leaves_nothing(self):
        data = self.sample.read_bytes()
        file = self.root / "broken.diary"
        changed = bytearray(data)
        changed[-63] ^= 1
        for contents, password in [(data, "错"), (changed, self.password), (data[:-1], self.password),
                                   (data + b"x", self.password)]:
            file.write_bytes(contents)
            before = set(self.root.iterdir())
            with self.assertRaises((InvalidTag, ValueError)):
                unpack(file, password, self.root / "partial", True)
            self.assertEqual(before, set(self.root.iterdir()))


if __name__ == "__main__":
    unittest.main()
