use @pony_asio_event_create[AsioEventID](owner: AsioEventNotify, fd: U32,
  flags: U32, nsec: U64, noisy: Bool)
use @pony_asio_event_unsubscribe[None](event: AsioEventID)
use @pony_asio_event_destroy[None](event: AsioEventID)
use @pony_asio_event_resubscribe_read[None](event: AsioEventID)
use @pony_os_stdin_setup[Bool]()
use @pony_os_stdin_read[USize](buffer: Pointer[U8] tag, size: USize)
use @pony_asio_mode[U32]()
use @pony_asio_read[Bool](event: AsioEventID, buffer: Pointer[U8] tag,
  size: USize)

interface InputNotify
  """Notification for data arriving on an input stream, as in ponyc."""
  fun ref apply(data: Array[U8] iso)
  fun ref dispose() => None

primitive _AsioMode
  """
  Whether the runtime runs completion-based I/O (io_uring, kqueue with
  aio).  Only hoof's runtime can; ponyc's never does.
  """
  fun complete(): U32 => 1 << 4   // the flag for a finished read

  fun completed(flags: U32): Bool => (flags and complete()) != 0

  fun completion(): Bool =>
    ifdef "hoofrt" then @pony_asio_mode() == 1 else false end

  fun read(event: AsioEventID, buf: Array[U8] box): Bool =>
    ifdef "hoofrt" then
      @pony_asio_read(event, buf.cpointer(), buf.size())
    else
      false
    end

actor Stdin is AsioEventNotify
  """
  Asynchronous access to stdin, with ponyc's interface.  It reads in one
  of three ways, chosen when the notifier is set:
  - completion: the runtime reads into a buffer and says when it's done
    (when the runtime can, and it works for this kind of file);
  - readiness: the runtime says when stdin can be read, then this reads;
  - a loop of reads, for a regular file, which is always readable.
  """
  var _notify: (InputNotify | None) = None
  var _chunk_size: USize = 32
  var _event: AsioEventID = AsioEvent.none()
  var _use_event: Bool = true
  var _completion: Bool = false
  var _pending: Array[U8] = Array[U8]

  new _create() =>
    None

  be apply(notify: (InputNotify iso | None), chunk_size: USize = 32) =>
    _chunk_size = chunk_size
    _set_notify(consume notify)

  be dispose() =>
    _set_notify(None)

  fun ref _set_notify(notify: (InputNotify iso | None)) =>
    match notify
    | None =>
      _close_event()
    else
      if _notify is None then
        _use_event = @pony_os_stdin_setup()
        if _AsioMode.completion() then
          _event = @pony_asio_event_create(this, 0, 0, 0, true)
          _completion = true
          if not _submit() then
            // This kind of file can't be read that way: fall back.
            _completion = false
            if _use_event then
              @pony_asio_event_resubscribe_read(_event)
            else
              _close_event()
              _loop_read()
            end
          end
        elseif _use_event then
          _event = @pony_asio_event_create(this, 0, AsioEvent.read(), 0, true)
        else
          _loop_read()
        end
      end
    end
    match _notify
    | let n: InputNotify => n.dispose()
    end
    _notify = consume notify

  fun ref _submit(): Bool =>
    _pending = Array[U8].init(0, _chunk_size)
    _AsioMode.read(_event, _pending)

  be _loop_read() =>
    if _read() then _loop_read() end

  be _event_notify(event: AsioEventID, flags: U32, arg: U32) =>
    if AsioEvent.disposable(flags) then
      @pony_asio_event_destroy(event)
    elseif not (_event is event) then
      None
    elseif _AsioMode.completed(flags) then
      _completed(arg.usize())
    elseif AsioEvent.readable(flags) then
      _read()
    end

  be _read_again() =>
    _read()

  fun ref _completed(len: USize) =>
    match _notify
    | let notify: InputNotify =>
      if len == 0 then
        _close_event()
        notify.dispose()
        _notify = None
      else
        let data = _pending = Array[U8]
        data.truncate(len)
        notify(consume data)
        if not _submit() then _close_event() end
      end
    end

  fun ref _read(): Bool =>
    match _notify
    | let notify: InputNotify =>
      var sum: USize = 0
      while true do
        let data = Array[U8].init(0, _chunk_size)
        let len = @pony_os_stdin_read(data.cpointer(), data.size())
        if len == USize.max_value() then
          return true      // would block: wait for the next event
        elseif len == 0 then
          _close_event()
          notify.dispose()
          _notify = None
          return false
        end
        data.truncate(len)
        notify(consume data)
        sum = sum + len
        if sum > 4096 then
          if _use_event then _read_again() end
          break
        end
      end
      true
    else
      _close_event()
      false
    end

  fun ref _close_event() =>
    if not _event.is_null() then
      @pony_asio_event_unsubscribe(_event)
      _event = AsioEvent.none()
    end
