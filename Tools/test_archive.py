"""Swift writes real DIARYAR fixtures on macOS. The portable reader runs without Swift."""
import base64
import json
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

from unpack_diary import InvalidTag, extension as media_extension, literal, render, styled_text, unpack

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ("Domain/Journal", "Domain/Content", "Privacy/DiaryBackup", "Privacy/DiaryCipher",
           "Storage/MediaVault", "Storage/MediaCipher", "Storage/VaultSession")

WRITER = r"""
import Foundation
import CryptoKit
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
        let first=Passage(beganAt:t,offsetSeconds:28800,city:"样本城市",place:"书桌",blocks:[DiaryBlock(text:"大字与小字",rtf:Data(repeating:61,count:820000)),photoBlock,DiaryBlock(kind:.drawing,assets:[sketch])])
        var a=JournalEntry(day:Day("2026-12-01")!,passages:[first],removals:[UUID():t])
        a.seal(at:t.addingTimeInterval(200))
        a.late=[Passage(beganAt:t.addingTimeInterval(300),blocks:[DiaryBlock(kind:.audio,assets:[clip])])]
        let rich=DiaryBlock(text:"窗外",rtf:Data(#"{\rtf1\ansi\pard\fs38\b\uc0\u31383 \u22806 }"#.utf8))
        let b=JournalEntry(day:Day("2026-12-02")!,passages:[Passage(beganAt:t.addingTimeInterval(86400),dateOnly:true,blocks:[photoBlock,rich])])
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


def extension(path, name):
    # Include the real shared methods without linking the iOS UI, SQLCipher or CloudKit.
    text = (ROOT / "Diary" / path).read_text(encoding="utf-8")
    return re.search(r"(?ms)^extension " + name + r" \{.*?^\}", text)[0]


class Interop(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        scratch = tempfile.TemporaryDirectory()
        cls.addClassCleanup(scratch.cleanup)
        cls.root = Path(scratch.name)
        writer = cls.root / "Writer.swift"
        writer.write_text(WRITER + extension("Transfer/Transfers.swift", "Progress") + "\n"
                          + extension("Storage/Synchronization.swift", "JournalEntry"), encoding="utf-8")
        exe = cls.root / "write"
        files = [ROOT / "Diary" / (name + ".swift") for name in SOURCES]
        sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
        subprocess.run(["xcrun", "swiftc", "-sdk", sdk, "-swift-version", "6", "-module-cache-path", cls.root / "modules",
                        *files, writer, "-o", exe], check=True)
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
        self.assertTrue(a["manualSeal"])
        self.assertFalse(b["manualSeal"])
        self.assertTrue({"fixedIDs", "removals", "restored"}.isdisjoint(a))
        self.assertEqual(base64.b64decode(p["blocks"][0]["rtf"]), b"=" * 820000)
        self.assertEqual(p["blocks"][1], b["passages"][0]["blocks"][0])
        md = (out / "2026-12-01.md").read_text(encoding="utf-8")
        self.assertIn("### **窗外**", (out / "2026-12-02.md").read_text(encoding="utf-8"))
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
        # Control words from JournalTypography.encoded on iOS 26.3. Colour,
        # tab and font tables are abbreviated; the UTF-16 runs are unaltered.
        rtf = (br"{\rtf1\ansi{\fonttbl\f0\fnil .SFUI-Regular;}{\*\expandedcolortbl;}"
               br"\pard\sl717\sa224\pardirnatural\f0\fs46 \uc0\u26631 \u39064 " + b"\\\n"
               br"\pard\sl592\sa224\pardirnatural\fs38 \uc0\u23567 \u26631 \u39064 " + b"\\\n"
               br"\pard\fi660\qj\fs31 \uc0\u27491 \u25991 \u19982 \f1\b \uc0\u21152 \u31895 "
               br"\f0\b0  \uc0\u21644  \f2\i \uc0\u26012 \u20307 \f0\i0  \uc0\u21450  "
               br"\strike \strikec2 \uc0\u21024 \u38500 \strike0\striked0  \uc0\u55357 \u56832 }")
        text = "标题\n小标题\n正文与加粗 和 斜体 及 删除 😀"
        self.assertEqual(styled_text(text, rtf), "## 标题\n### 小标题\n正文与**加粗** 和 *斜体* 及 ~~删除~~ 😀")
        self.assertEqual(styled_text("Large", br"{\rtf1\pard\qj\fs46 Large}"), "Large")
        self.assertEqual(styled_text("大😀", br"{\rtf1\b\uc1\u22823?\u-10179?\u-8704?}"), "**大😀**")
        self.assertEqual(styled_text("a&b", br"{\rtf1 a{\b &}b}"), r"a**\&**b")
        unsafe = "原文 [到这里](file) <tag>"
        for content in [rtf, rtf[:-1], br"{\rtf1{\field secret}}", br"{\rtf1\u5000000}",
                        br"{\rtf1\b\bin42}", br"{\rtf1\ansi" + b"{" * 80]:
            self.assertEqual(styled_text(unsafe, content), literal(unsafe))

    def test_invalid_entry_metadata(self):
        entry = dict(day="2026-12-01", passages=[], late=[], removals=[])
        for change in [dict(day="2026-02-30"), dict(day="../../other"), dict(removals=[1]),
                       dict(restored=["invalid", 1]), dict(fixedIDs=["bad"]), dict(late=[{}])]:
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
