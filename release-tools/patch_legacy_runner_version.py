"""Retain the proven Win7 runner while updating its Windows version resource.

The Windows 7/8 edition ships the 1.0.52 runner (nexapos_mobile.exe), the one known to start on real Windows 7, with
each release's app code beside it. The runner's version resource is what the app reads its own version from
(package_info_plus reads ProductVersion), so it must say the release being built - otherwise the updater would keep
offering the same update.

Up to 1.0.97+99 the new label was exactly as long as "1.0.52+53" and was swapped in place. 1.0.98+100 is one character
longer, so the version block (VS_VERSIONINFO) is now rebuilt with correct lengths, and the resource data stored after
it inside .rsrc (the Win7 manifest) moves along by the growth. Nothing outside .rsrc changes. Inside it, only the
version block, the bytes that move, and the directory entries pointing at them change. Before the file is written the
result is compared byte by byte with the original, and after it is written it is read back through Windows' own
version and resource loaders; any surprise stops the build.
"""

import argparse
import ctypes
import hashlib
from pathlib import Path
import struct
import sys

RT_VERSION = 16
FIXED_SIGNATURE = bytes.fromhex("bd04effe")  # VS_FIXEDFILEINFO.dwSignature, little-endian
VERSION_KEYS = ("FileVersion", "ProductVersion")


def _align(value: int, to: int) -> int:
    return (value + to - 1) & ~(to - 1)


# --- the version block -------------------------------------------------------------------------------------------


class Node:
    """One VS_VERSIONINFO / StringFileInfo / StringTable / String / VarFileInfo / Var block."""

    def __init__(self, key: str, wtype: int, value_len: int, value: bytes, children: list):
        self.key = key
        self.wtype = wtype
        self.value_len = value_len
        self.value = value
        self.children = children


def parse_node(blob: bytes, pos: int):
    if pos + 6 > len(blob):
        raise ValueError("Truncated version resource")
    length, value_len, wtype = struct.unpack_from("<HHH", blob, pos)
    end = pos + length
    if length < 6 or end > len(blob) or wtype not in (0, 1):
        raise ValueError("Malformed version resource block")
    key_end = pos + 6
    while blob[key_end:key_end + 2] != b"\0\0":
        key_end += 2
        if key_end + 2 > end:
            raise ValueError("Unterminated version resource key")
    key = blob[pos + 6:key_end].decode("utf-16le")
    at = _align(key_end + 2, 4)
    size = value_len * 2 if wtype == 1 else value_len
    if at + size > end:
        raise ValueError("Version resource value overruns its block")
    value = bytes(blob[at:at + size])
    at = _align(at + size, 4)
    children = []
    while at < end:
        child, child_end = parse_node(blob, at)
        if child_end > end:
            raise ValueError("Version resource child overruns its parent")
        children.append(child)
        at = _align(child_end, 4)
    return Node(key, wtype, value_len, value, children), end


def build_node(node: Node) -> bytes:
    out = bytearray(6)
    out += node.key.encode("utf-16le") + b"\0\0"
    out += bytes(_align(len(out), 4) - len(out))
    out += node.value
    for child in node.children:
        out += bytes(_align(len(out), 4) - len(out))
        out += build_node(child)
    if len(out) > 0xFFFF:
        raise ValueError("Version resource block too large")
    struct.pack_into("<HHH", out, 0, len(out), node.value_len, node.wtype)
    return bytes(out)


def _version_parts(version: str, build: int):
    parts = version.split(".")
    if len(parts) != 3 or not all(part.isdigit() for part in parts):
        raise ValueError(f"Expected a three-part release version, got {version!r}")
    numbers = [int(part) for part in parts]
    if not all(0 <= n <= 0xFFFF for n in numbers + [build]):
        raise ValueError("Version numbers must fit Windows' 16-bit fields")
    return (numbers[0] << 16) | numbers[1], (numbers[2] << 16) | build


def patch_version_block(blob: bytes, old: str, new: str, old_build: int, new_build: int) -> bytes:
    root, end = parse_node(blob, 0)
    if end != len(blob) or root.key != "VS_VERSION_INFO" or build_node(root) != blob:
        raise ValueError("The runner's version resource does not rebuild byte for byte; refusing to touch it")

    old_text = f"{old}+{old_build}"
    new_text = f"{new}+{new_build}"
    strings = [s for info in root.children if info.key == "StringFileInfo" for table in info.children for s in table.children]
    targets = [s for s in strings if s.key in VERSION_KEYS]
    if sorted(s.key for s in targets) != sorted(VERSION_KEYS):
        raise ValueError("Unexpected Win7 runner version strings")
    for string in targets:
        if string.wtype != 1 or string.value_len != len(old_text) + 1 or string.value != (old_text + "\0").encode("utf-16le"):
            raise ValueError("Unexpected Win7 runner version strings")
        string.value = (new_text + "\0").encode("utf-16le")
        string.value_len = len(new_text) + 1

    fixed = bytearray(root.value)
    if len(fixed) != 52 or fixed[:4] != FIXED_SIGNATURE:
        raise ValueError("Expected exactly one Windows fixed version resource")
    expected_old = _version_parts(old, old_build)
    expected_new = _version_parts(new, new_build)
    for ms_offset in (8, 16):  # dwFileVersionMS/LS, dwProductVersionMS/LS
        if struct.unpack_from("<II", fixed, ms_offset) != expected_old:
            raise ValueError("Unexpected Windows fixed file/product version")
        struct.pack_into("<II", fixed, ms_offset, *expected_new)
    root.value = bytes(fixed)

    patched = build_node(root)
    again, again_end = parse_node(patched, 0)
    if again_end != len(patched) or build_node(again) != patched:
        raise ValueError("Rebuilt version resource does not read back")
    return patched


# --- the executable ----------------------------------------------------------------------------------------------


class Image:
    def __init__(self, data: bytes):
        self.data = data
        if data[:2] != b"MZ":
            raise ValueError("Not a Windows executable")
        pe = struct.unpack_from("<I", data, 0x3C)[0]
        if data[pe:pe + 4] != b"PE\0\0":
            raise ValueError("Not a PE file")
        count = struct.unpack_from("<H", data, pe + 6)[0]
        optional_size = struct.unpack_from("<H", data, pe + 20)[0]
        optional = pe + 24
        if struct.unpack_from("<H", data, optional)[0] != 0x20B:
            raise ValueError("Expected the 64-bit Win7 runner")
        self.checksum_offset = optional + 64
        self.resource_dir_offset = optional + 112 + 8 * 2
        table = optional + optional_size
        self.sections = []
        for index in range(count):
            header = table + 40 * index
            name, vsize, va, raw_size, raw_ptr = struct.unpack_from("<8sIIII", data, header)
            self.sections.append({"name": name.rstrip(b"\0").decode("ascii", "replace"), "vsize": vsize, "va": va,
                                  "raw_size": raw_size, "raw_ptr": raw_ptr, "header": header})

    def resources(self):
        """The .rsrc section, every resource as (path, data-entry offset, rva, size), and where the directory ends."""
        rva, size = struct.unpack_from("<II", self.data, self.resource_dir_offset)
        holders = [s for s in self.sections if s["va"] <= rva < s["va"] + max(s["vsize"], s["raw_size"])]
        if len(holders) != 1 or holders[0]["name"] != ".rsrc":
            raise ValueError("Resource directory is not in a single .rsrc section")
        section = holders[0]
        base = rva - section["va"] + section["raw_ptr"]
        leaves = []
        directory_end = base

        def walk(offset, path):
            nonlocal directory_end
            if len(path) > 3:
                raise ValueError("Resource directory too deep")
            named, ids = struct.unpack_from("<HH", self.data, offset + 12)
            directory_end = max(directory_end, offset + 16 + 8 * (named + ids))
            for index in range(named + ids):
                name_id, target = struct.unpack_from("<II", self.data, offset + 16 + 8 * index)
                if name_id & 0x80000000:
                    name_at = base + (name_id & 0x7FFFFFFF)
                    chars = struct.unpack_from("<H", self.data, name_at)[0]
                    directory_end = max(directory_end, name_at + 2 + 2 * chars)
                    key = self.data[name_at + 2:name_at + 2 + 2 * chars].decode("utf-16le")
                else:
                    key = name_id
                if target & 0x80000000:
                    walk(base + (target & 0x7FFFFFFF), path + (key,))
                else:
                    entry = base + target
                    directory_end = max(directory_end, entry + 16)
                    data_rva, data_size = struct.unpack_from("<II", self.data, entry)
                    leaves.append((path + (key,), entry, data_rva, data_size))

        walk(base, ())
        return section, (rva, size), leaves, directory_end


def pe_checksum(data: bytes, checksum_offset: int) -> int:
    total = 0
    padded = data + (b"\0" if len(data) % 2 else b"")
    for offset in range(0, len(padded), 2):
        if checksum_offset <= offset < checksum_offset + 4:
            continue
        total += padded[offset] | (padded[offset + 1] << 8)
        total = (total & 0xFFFF) + (total >> 16)
    total = (total & 0xFFFF) + (total >> 16)
    return (total + len(data)) & 0xFFFFFFFF


def rebuild(original: bytes, old: str, new: str, old_build: int, new_build: int):
    image = Image(original)
    section, (dir_rva, dir_size), leaves, directory_end = image.resources()
    versions = [leaf for leaf in leaves if leaf[0][0] == RT_VERSION]
    if len(versions) != 1:
        raise ValueError("Expected exactly one version resource")
    version_path, version_entry, version_rva, version_size = versions[0]

    def file_offset(rva):
        return rva - section["va"] + section["raw_ptr"]

    used_end = section["va"] + section["vsize"]
    if section["vsize"] > section["raw_size"] or dir_rva != section["va"] or dir_size != section["vsize"]:
        raise ValueError("Unexpected .rsrc layout")
    if directory_end > file_offset(version_rva):
        raise ValueError("Resource directory lies after the version data")
    others = [leaf for leaf in leaves if leaf is not versions[0]]
    for _, _, rva, size in others:
        if rva < version_rva + version_size and rva + size > version_rva:
            raise ValueError("Resource data overlaps the version block")
        if rva < section["va"] or rva + size > used_end:
            raise ValueError("Resource data outside .rsrc")

    old_block = original[file_offset(version_rva):file_offset(version_rva) + version_size]
    new_block = patch_version_block(old_block, old, new, old_build, new_build)

    later = [leaf for leaf in others if leaf[2] > version_rva]
    tail_start = min((leaf[2] for leaf in later), default=used_end)
    if later and tail_start % 8:
        raise ValueError("Resource data after the version block is not 8-byte aligned")
    gap = original[file_offset(version_rva) + version_size:file_offset(tail_start)]
    if any(gap):
        raise ValueError("Unexpected bytes between the version block and the data after it")
    shift = max(0, _align(version_rva + len(new_block), 8) - tail_start) if later else 0
    new_used_end = max(used_end + shift, version_rva + len(new_block))
    following = [s["va"] for s in image.sections if s["va"] > section["va"]]
    if new_used_end - section["va"] > section["raw_size"] or (following and new_used_end > min(following)):
        raise ValueError("Not enough room in .rsrc for the longer version label")
    slack = original[file_offset(used_end):file_offset(new_used_end)]
    if any(slack):
        raise ValueError("The .rsrc padding the version growth would use is not empty")

    data = bytearray(original)
    tail = original[file_offset(tail_start):file_offset(used_end)]
    data[file_offset(version_rva):file_offset(new_used_end)] = bytes(new_used_end - version_rva)
    data[file_offset(version_rva):file_offset(version_rva) + len(new_block)] = new_block
    data[file_offset(tail_start + shift):file_offset(used_end + shift)] = tail
    struct.pack_into("<I", data, version_entry + 4, len(new_block))
    for _, entry, rva, _ in later:
        struct.pack_into("<I", data, entry, rva + shift)
    new_vsize = new_used_end - section["va"]
    struct.pack_into("<I", data, section["header"] + 8, new_vsize)
    struct.pack_into("<I", data, image.resource_dir_offset + 4, new_vsize)
    if struct.unpack_from("<I", original, image.checksum_offset)[0]:
        struct.pack_into("<I", data, image.checksum_offset, pe_checksum(bytes(data), image.checksum_offset))

    # Every changed byte must be one of: the .rsrc size fields, the checksum, the moved entries' fields, or the
    # stretch of .rsrc from the version block to the new end.
    allowed = set(range(section["header"] + 8, section["header"] + 12))
    allowed |= set(range(image.resource_dir_offset + 4, image.resource_dir_offset + 8))
    allowed |= set(range(image.checksum_offset, image.checksum_offset + 4))
    allowed |= set(range(version_entry + 4, version_entry + 8))
    for _, entry, _, _ in later:
        allowed |= set(range(entry, entry + 4))
    allowed |= set(range(file_offset(version_rva), file_offset(new_used_end)))
    if len(data) != len(original):
        raise ValueError("Runner size changed")
    stray = [offset for offset in range(len(data)) if data[offset] != original[offset] and offset not in allowed]
    if stray:
        raise ValueError(f"Unexpected change at file offset {stray[0]:#x}")

    patched = Image(bytes(data))
    p_section, _, p_leaves, _ = patched.resources()
    if [leaf[0] for leaf in p_leaves] != [leaf[0] for leaf in leaves]:
        raise ValueError("Resource list changed")
    for (path, _, rva, size), (_, _, p_rva, p_size) in zip(leaves, p_leaves):
        before = original[file_offset(rva):file_offset(rva) + size]
        after = bytes(data[p_rva - p_section["va"] + p_section["raw_ptr"]:p_rva - p_section["va"] + p_section["raw_ptr"] + p_size])
        if after != (new_block if path == version_path else before):
            raise ValueError(f"Resource {path} changed")
    for before, after in zip(image.sections, patched.sections):
        if before["name"] != ".rsrc":
            if before != after or original[before["raw_ptr"]:before["raw_ptr"] + before["raw_size"]] != data[after["raw_ptr"]:after["raw_ptr"] + after["raw_size"]]:
                raise ValueError(f"Section {before['name']} changed")
    resources = {path: (new_block if path == version_path else original[file_offset(rva):file_offset(rva) + size])
                 for path, _, rva, size in leaves}
    return bytes(data), shift, resources


# --- what Windows itself sees ------------------------------------------------------------------------------------


def verify_with_windows(path: Path, new_text: str, fixed_expected, resources) -> None:
    if sys.platform != "win32":
        raise RuntimeError("The Win7 runner must be patched and checked on Windows")
    from ctypes import wintypes

    version = ctypes.WinDLL("version", use_last_error=True)
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    version.GetFileVersionInfoSizeW.argtypes = [wintypes.LPCWSTR, ctypes.POINTER(wintypes.DWORD)]
    version.GetFileVersionInfoSizeW.restype = wintypes.DWORD
    version.GetFileVersionInfoW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD, ctypes.c_void_p]
    version.GetFileVersionInfoW.restype = wintypes.BOOL
    version.VerQueryValueW.argtypes = [ctypes.c_void_p, wintypes.LPCWSTR, ctypes.POINTER(ctypes.c_void_p), ctypes.POINTER(wintypes.UINT)]
    version.VerQueryValueW.restype = wintypes.BOOL
    kernel.LoadLibraryExW.argtypes = [wintypes.LPCWSTR, wintypes.HANDLE, wintypes.DWORD]
    kernel.LoadLibraryExW.restype = ctypes.c_void_p
    kernel.FindResourceExW.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, wintypes.WORD]
    kernel.FindResourceExW.restype = ctypes.c_void_p
    kernel.SizeofResource.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
    kernel.SizeofResource.restype = wintypes.DWORD
    kernel.LoadResource.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
    kernel.LoadResource.restype = ctypes.c_void_p
    kernel.LockResource.argtypes = [ctypes.c_void_p]
    kernel.LockResource.restype = ctypes.c_void_p
    kernel.FreeLibrary.argtypes = [ctypes.c_void_p]
    kernel.FreeLibrary.restype = wintypes.BOOL

    file = str(path.resolve())
    size = version.GetFileVersionInfoSizeW(file, None)
    if not size:
        raise ValueError("Windows cannot read the runner's version information")
    buffer = ctypes.create_string_buffer(size)
    if not version.GetFileVersionInfoW(file, 0, size, buffer):
        raise ValueError("Windows cannot read the runner's version information")

    def query(sub_block):
        pointer, length = ctypes.c_void_p(), wintypes.UINT()
        if not version.VerQueryValueW(buffer, sub_block, ctypes.byref(pointer), ctypes.byref(length)) or not pointer.value:
            raise ValueError(f"Windows cannot find {sub_block} in the runner")
        return pointer.value, length.value

    fixed_at, fixed_length = query("\\")
    fixed = ctypes.string_at(fixed_at, fixed_length)
    if fixed_length != 52 or fixed[:4] != FIXED_SIGNATURE:
        raise ValueError("Windows reads no fixed version from the runner")
    for ms_offset in (8, 16):
        if struct.unpack_from("<II", fixed, ms_offset) != fixed_expected:
            raise ValueError("Windows reads a different fixed version")
    translation_at, translation_length = query("\\VarFileInfo\\Translation")
    if translation_length < 4:
        raise ValueError("Windows reads no language for the runner")
    language, codepage = struct.unpack("<HH", ctypes.string_at(translation_at, 4))
    for key in VERSION_KEYS:
        text_at, _ = query(f"\\StringFileInfo\\{language:04x}{codepage:04x}\\{key}")
        if ctypes.wstring_at(text_at) != new_text:
            raise ValueError(f"Windows reads {key} as {ctypes.wstring_at(text_at)!r}")

    # Mapped as an image (the loader validates the layout; no code runs), every resource reads back as expected.
    module = kernel.LoadLibraryExW(file, None, 0x20)  # LOAD_LIBRARY_AS_IMAGE_RESOURCE
    if not module:
        raise ValueError(f"Windows will not map the patched runner as an image (error {ctypes.get_last_error()})")
    try:
        for (rtype, name, lang), expected in resources.items():
            if not all(isinstance(part, int) for part in (rtype, name, lang)):
                raise ValueError("Named resources are not expected in the runner")
            found = kernel.FindResourceExW(module, ctypes.c_void_p(rtype), ctypes.c_void_p(name), lang)
            if not found:
                raise ValueError(f"Windows cannot find resource {(rtype, name, lang)}")
            length = kernel.SizeofResource(module, found)
            loaded = kernel.LockResource(kernel.LoadResource(module, found))
            if not loaded or ctypes.string_at(loaded, length) != expected:
                raise ValueError(f"Windows reads resource {(rtype, name, lang)} differently")
    finally:
        kernel.FreeLibrary(module)


def patch(path: Path, old: str, new: str, old_build: int, new_build: int) -> None:
    original = path.read_bytes()
    data, shift, resources = rebuild(original, old, new, old_build, new_build)
    path.write_bytes(data)
    verify_with_windows(path, f"{new}+{new_build}", _version_parts(new, new_build), resources)
    print(f"Patched Win7 runner to {new}+{new_build} (resource data after the version block moved {shift} bytes): "
          f"{hashlib.sha256(data).hexdigest()}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("runner", type=Path)
    parser.add_argument("--old", default="1.0.52")
    parser.add_argument("--new", required=True)
    parser.add_argument("--old-build", type=int, default=53)
    parser.add_argument("--new-build", type=int, required=True)
    args = parser.parse_args()
    patch(args.runner, args.old, args.new, args.old_build, args.new_build)
