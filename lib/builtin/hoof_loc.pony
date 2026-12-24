"""
hoof: what __loc makes, a SourceLoc.
"""

class val HoofSourceLoc is SourceLoc
  let _file: String
  let _type_name: String
  let _method_name: String
  let _line: USize
  let _pos: USize

  new val create(file': String, type_name': String, method_name': String,
    line': USize, pos': USize)
  =>
    _file = file'
    _type_name = type_name'
    _method_name = method_name'
    _line = line'
    _pos = pos'

  fun file(): String => _file
  fun type_name(): String => _type_name
  fun method_name(): String => _method_name
  fun line(): USize => _line
  fun pos(): USize => _pos
