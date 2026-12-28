"""Build the local package's production module for standalone swiftc consumers."""
import subprocess

DOMAIN_DIRECTORY = "DiaryDomain/Sources/DiaryDomain"
ARCHIVE_SOURCES = (
    "Diary/Privacy/DiaryBackup.swift", "Diary/Privacy/DiaryCipher.swift",
    "Diary/Storage/MediaVault.swift", "Diary/Storage/MediaCipher.swift",
    "Diary/Storage/VaultSession.swift", "Diary/Transfer/TransferFile.swift",
)


def compile_domain(root, folder, swiftc):
    directory = root / DOMAIN_DIRECTORY
    sources = sorted(p.relative_to(root).as_posix() for p in directory.rglob("*.swift"))
    obj = folder / "DiaryDomain.o"
    subprocess.run([*swiftc, "-module-name", "DiaryDomain", "-whole-module-optimization",
                    "-emit-module", "-emit-module-path", folder / "DiaryDomain.swiftmodule",
                    "-emit-object", *sources, "-o", obj], cwd=root, check=True)
    return obj
