"""
The part of ponyc's files package hoof uses, for building hoof with
boot/pony2c.awk: paths, reading and writing whole files, and directory
listings, over a few of boot/rt.c's functions.
"""

class val FileAuth
  new val create(root: Any) => None

class val FilePath
  let path: String
  new val create(auth: FileAuth, path': String) => path = path'
  fun exists(): Bool => @rt_file_kind(path) != 0

class FileInfo
  let directory: Bool
  let file: Bool
  let size: USize
  new create(fp: FilePath) ? =>
    let k = @rt_file_kind(fp.path)
    if k == 0 then error end
    directory = k == 2
    file = k == 1
    size = @rt_file_size(fp.path)

class Directory
  let path: FilePath
  new create(fp: FilePath) ? =>
    if @rt_file_kind(fp.path) != 2 then error end
    path = fp
  fun entries(): Array[String] iso^ ? => @rt_dir_entries(path.path)

primitive FileError

class File
  let path: FilePath
  var _text: String = ""
  var _writing: Bool = false
  new open(fp: FilePath) =>
    path = fp
    _text = try @rt_read_file(fp.path) else "" end
  new create(fp: FilePath) =>
    path = fp
    _writing = true
  fun size(): USize => _text.size()
  fun ref read_string(n: USize): String iso^ => _text.substring(0, n.isize())
  fun ref set_length(n: USize): Bool => @rt_write_file(path.path, "", false)
  fun ref write(s: String): Bool => @rt_write_file(path.path, s, true)
  fun ref dispose() => None

primitive OpenFile
  fun apply(fp: FilePath): (File | FileError) =>
    if @rt_file_kind(fp.path) == 1 then File.open(fp) else FileError end

primitive CreateFile
  fun apply(fp: FilePath): (File | FileError) =>
    if @rt_write_file(fp.path, "", false) then File.create(fp) else FileError end

primitive Path
  fun is_abs(p: String): Bool => p.at("/")

  fun join(p: String, next: String): String =>
    if (p.size() == 0) or is_abs(next) then clean(next) else clean(p + "/" + next) end

  fun clean(p: String): String =>
    """Without empty, . and resolvable .. elements; "." if nothing is left."""
    let parts = Array[String]
    for e in p.split_by("/").values() do
      if (e.size() == 0) or (e == ".") then continue end
      if (e == "..") and (parts.size() > 0) and (try parts(parts.size() - 1)? != ".." else false end) then
        try parts.pop()? end
        continue
      end
      if (e == "..") and is_abs(p) then continue end
      parts.push(e)
    end
    let r = "/".join(parts.values())
    if is_abs(p) then "/" + r elseif r.size() == 0 then "." else r end

  fun dir(p: String): String =>
    let c = clean(p)
    try
      let i = c.rfind("/")?
      if i == 0 then "/" else c.substring(0, i) end
    else
      "."
    end

  fun base(p: String, with_ext: Bool = true): String =>
    let c = clean(p)
    let b = try c.substring(c.rfind("/")? + 1) else c end
    if with_ext then b else try b.substring(0, b.rfind(".")?) else b end end

  fun abs(p: String): String =>
    if is_abs(p) then clean(p) else join(@rt_cwd(), p) end

  fun cwd(): String => @rt_cwd()
