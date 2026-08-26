# V4L2 capture via ccall to libc. No OpenCV, no Julia packages.
#
# The ABI (ioctl numbers, struct sizes, field offsets) is taken from
# ../flirpy/scripts/v4l2_abi_probe.c, which prints it from
# <linux/videodev2.h> as compiled on this kernel (Linux x86_64).

# ───────────────────────────── V4L2 ABI (this kernel) ───────────────────────
const VIDIOC_QUERYCAP  = UInt(2154321408)
const VIDIOC_S_FMT     = UInt(3234878981)
const VIDIOC_REQBUFS   = UInt(3222558216)
const VIDIOC_QUERYBUF  = UInt(3227014665)
const VIDIOC_QBUF      = UInt(3227014671)
const VIDIOC_DQBUF     = UInt(3227014673)
const VIDIOC_STREAMON  = UInt(1074026002)
const VIDIOC_STREAMOFF = UInt(1074026003)

const V4L2_BUF_TYPE_VIDEO_CAPTURE = Int32(1)
const V4L2_MEMORY_MMAP            = Int32(1)
const V4L2_FIELD_NONE             = Int32(1)
const V4L2_PIX_FMT_Y16            = UInt32(0x20363159)   # "Y16 " little-endian

const SZ_FORMAT    = 208
const SZ_REQBUFS   = 20
const SZ_BUFFER    = 88

# v4l2_format: type@0, fmt@8. v4l2_pix_format (inside fmt, offset+8): width@8,
# height@12, pixelformat@16, field@20, bytesperline@24, sizeimage@28.
const OFF_FMT_TYPE = 0
const OFF_PIX_W    = 8
const OFF_PIX_H    = 12
const OFF_PIX_FCC  = 16
const OFF_PIX_FLD  = 20
const OFF_PIX_BPL  = 24
const OFF_PIX_SZ   = 28

# v4l2_requestbuffers: count@0, type@4, memory@8.
const OFF_RB_COUNT = 0
const OFF_RB_TYPE  = 4
const OFF_RB_MEM   = 8

# v4l2_buffer: index@0, type@4, bytesused@8, flags@12, field@16, timestamp@24,
# sequence@56, memory@60, m.offset@64, length@72.
const OFF_BUF_IDX   = 0
const OFF_BUF_TYPE  = 4
const OFF_BUF_USED  = 8
const OFF_BUF_FLAGS = 12
const OFF_BUF_MEM   = 60
const OFF_BUF_OFF   = 64
const OFF_BUF_LEN   = 72

# fcntl / sys/mman constants (Linux x86_64).
const O_RDWR     = Int32(2)
const O_NONBLOCK = Int32(2048)
const PROT_READ  = Int32(1)
const PROT_WRITE = Int32(2)
const MAP_SHARED = Int32(1)
const MAP_FAILED = reinterpret(Ptr{Cvoid}, typemax(UInt))
const POLLIN     = Int16(1)
const EAGAIN     = 11
const EINTR      = 4

const LIBC = "libc.so.6"

# errno access (robust across the FFI boundary).
@inline errno() = unsafe_load(ccall((:__errno_location, LIBC), Ptr{Int32}, ()))

# Little-endian field access on a byte buffer.
@inline function put32!(buf::Vector{UInt8}, off::Int, v::UInt32)
    reinterpret(UInt32, @view buf[off+1:off+4])[1] = v
    return buf
end
@inline function get32(buf::Vector{UInt8}, off::Int)
    return reinterpret(UInt32, @view buf[off+1:off+4])[1]
end

# Retry an ioctl across EINTR. Returns the raw rc (0 on success, -1 on error).
function xioctl(fd::Int32, req::UInt, arg)
    argptr = Ptr{Cvoid}(arg)
    r = ccall((:ioctl, LIBC), Int32, (Int32, UInt, Ptr{Cvoid}), fd, req, argptr)
    while r == -1 && errno() == EINTR
        r = ccall((:ioctl, LIBC), Int32, (Int32, UInt, Ptr{Cvoid}), fd, req, argptr)
    end
    return r
end

# ─────────────────────────────── V4L2 capture ───────────────────────────────
mutable struct MmapBuffer
    start::Ptr{Cvoid}
    length::Int
end
MmapBuffer() = MmapBuffer(C_NULL, 0)

# Julia representation of `struct pollfd { int fd; short events; short revents; }`.
# 8 bytes: fd(4) + events(2) + revents(2).
struct PollFD
    fd::Int32
    events::Int16
    revents::Int16
end
PollFD(fd::Integer, ev::Integer) = PollFD(Int32(fd), Int16(ev), Int16(0))

"""
    capture(dev="/dev/video0"; n_warmup=25, timeout_ms=2000, verbose=true)

Open the Lepton, negotiate Y16 80×63 (telemetry-on) format, stream via mmap'd
buffers, and return `(image, telemetry_row0, width, height)` from the first
valid frame after warm-up. `image` is a `Matrix{UInt16}` of centi-Kelvin
counts (60×80 for a Lepton 2.x); `telemetry_row0` is the first telemetry row
(80 words) to be passed to [`decode_telemetry`](@ref).
"""
function capture(dev::AbstractString="/dev/video0";
                 n_warmup::Int=25, timeout_ms::Int=2000, verbose::Bool=true)
    fd = ccall((:open, LIBC), Int32, (Ptr{UInt8}, Int32, UInt32),
               pointer(Vector{UInt8}(codeunits(dev * "\0"))), O_RDWR | O_NONBLOCK, UInt32(0))
    fd == -1 && error("open($dev) failed: errno=$(errno())")
    try
        return _capture_inner(fd, n_warmup, timeout_ms; verbose=verbose)
    finally
        ccall((:close, LIBC), Int32, (Int32,), fd)
    end
end

function _setup_capture(fd::Int32; verbose::Bool=true)
    # --- S_FMT: request Y16, 80x63 (60 image + 3 telemetry rows) ---
    fmt = zeros(UInt8, SZ_FORMAT)
    put32!(fmt, OFF_FMT_TYPE, UInt32(V4L2_BUF_TYPE_VIDEO_CAPTURE))
    put32!(fmt, OFF_PIX_W,    UInt32(80))
    put32!(fmt, OFF_PIX_H,    UInt32(63))
    put32!(fmt, OFF_PIX_FCC,  V4L2_PIX_FMT_Y16)
    put32!(fmt, OFF_PIX_FLD,  UInt32(V4L2_FIELD_NONE))
    rc = xioctl(fd, VIDIOC_S_FMT, pointer(fmt))
    rc == -1 && error("VIDIOC_S_FMT failed: errno=$(errno())")
    width  = Int(get32(fmt, OFF_PIX_W))
    height = Int(get32(fmt, OFF_PIX_H))
    if verbose
        @printf("Negotiated format: %dx%d Y16\n", width, height)
    end
    if width != 80
        @warn "Unexpected width $width (expected 80); proceeding anyway"
    end

    # --- REQBUFS: ask for N mmap'd buffers ---
    nbufs = 3
    req = zeros(UInt8, SZ_REQBUFS)
    put32!(req, OFF_RB_COUNT, UInt32(nbufs))
    put32!(req, OFF_RB_TYPE,  UInt32(V4L2_BUF_TYPE_VIDEO_CAPTURE))
    put32!(req, OFF_RB_MEM,   UInt32(V4L2_MEMORY_MMAP))
    rc = xioctl(fd, VIDIOC_REQBUFS, pointer(req))
    rc == -1 && error("VIDIOC_REQBUFS failed: errno=$(errno())")
    nbufs = Int(get32(req, OFF_RB_COUNT))
    nbufs == 0 && error("No mmap buffers granted")
    if verbose
        @printf("Granted %d mmap buffers\n", nbufs)
    end

    # --- QUERYBUF + mmap each buffer ---
    bufs = [MmapBuffer() for _ in 1:nbufs]
    bufreq = zeros(UInt8, SZ_BUFFER)
    for i in 1:nbufs
        fill!(bufreq, 0)
        put32!(bufreq, OFF_BUF_IDX,  UInt32(i - 1))
        put32!(bufreq, OFF_BUF_TYPE, UInt32(V4L2_BUF_TYPE_VIDEO_CAPTURE))
        put32!(bufreq, OFF_BUF_MEM,  UInt32(V4L2_MEMORY_MMAP))
        rc = xioctl(fd, VIDIOC_QUERYBUF, pointer(bufreq))
        rc == -1 && error("VIDIOC_QUERYBUF[$i] failed: errno=$(errno())")
        length_i = Int(get32(bufreq, OFF_BUF_LEN))
        offset_i = Int(get32(bufreq, OFF_BUF_OFF))
        p = ccall((:mmap, LIBC), Ptr{Cvoid},
                  (Ptr{Cvoid}, UInt, Int32, Int32, Int32, Int64),
                  C_NULL, UInt(length_i), PROT_READ | PROT_WRITE, MAP_SHARED,
                  fd, Int64(offset_i))
        p == MAP_FAILED && error("mmap[$i] failed: errno=$(errno())")
        bufs[i] = MmapBuffer(p, length_i)

        # Queue the buffer for capture.
        fill!(bufreq, 0)
        put32!(bufreq, OFF_BUF_IDX,  UInt32(i - 1))
        put32!(bufreq, OFF_BUF_TYPE, UInt32(V4L2_BUF_TYPE_VIDEO_CAPTURE))
        put32!(bufreq, OFF_BUF_MEM,  UInt32(V4L2_MEMORY_MMAP))
        rc = xioctl(fd, VIDIOC_QBUF, pointer(bufreq))
        rc == -1 && error("VIDIOC_QBUF[$i] failed: errno=$(errno())")
    end

    # --- STREAMON ---
    typebuf = zeros(UInt8, 4)
    put32!(typebuf, 0, UInt32(V4L2_BUF_TYPE_VIDEO_CAPTURE))
    rc = xioctl(fd, VIDIOC_STREAMON, pointer(typebuf))
    rc == -1 && error("VIDIOC_STREAMON failed: errno=$(errno())")

    return bufs, bufreq, width, height
end

function _teardown_capture(fd::Int32, bufs::Vector{MmapBuffer})
    typebuf = zeros(UInt8, 4)
    put32!(typebuf, 0, UInt32(V4L2_BUF_TYPE_VIDEO_CAPTURE))
    xioctl(fd, VIDIOC_STREAMOFF, pointer(typebuf))
    for b in bufs
        if b.start != C_NULL && b.start != MAP_FAILED
            ccall((:munmap, LIBC), Int32, (Ptr{Cvoid}, UInt), b.start, UInt(b.length))
        end
    end
end

function _capture_inner(fd::Int32, n_warmup::Int, timeout_ms::Int; verbose::Bool=true)
    bufs, bufreq, width, height = _setup_capture(fd; verbose=verbose)
    try
        return _grab_valid_frame(fd, bufs, bufreq, width, height,
                                  n_warmup, timeout_ms)
    finally
        _teardown_capture(fd, bufs)
    end
end

# Block until a buffer is readable (poll), then dequeue and return its bytes.
function _dqbuf(fd::Int32, bufs::Vector{MmapBuffer}, bufreq::Vector{UInt8},
                timeout_ms::Int)
    pfds = [PollFD(fd, POLLIN)]
    nready = ccall((:poll, LIBC), Int32,
                   (Ptr{PollFD}, UInt, Int32), pointer(pfds), UInt(1), Int32(timeout_ms))
    if nready == -1
        errno() == EINTR && return (false, 0, C_NULL, 0, Int16(0))
        error("poll failed: errno=$(errno())")
    end
    if nready == 0
        return (false, 0, C_NULL, 0, Int16(0))  # timeout
    end
    rev = pfds[1].revents

    fill!(bufreq, 0)
    put32!(bufreq, OFF_BUF_TYPE, UInt32(V4L2_BUF_TYPE_VIDEO_CAPTURE))
    put32!(bufreq, OFF_BUF_MEM,  UInt32(V4L2_MEMORY_MMAP))
    rc = xioctl(fd, VIDIOC_DQBUF, pointer(bufreq))
    if rc == -1
        errno() == EAGAIN && return (false, 0, C_NULL, 0, rev)
        error("VIDIOC_DQBUF failed: errno=$(errno())")
    end
    idx  = Int(get32(bufreq, OFF_BUF_IDX)) + 1
    used = Int(get32(bufreq, OFF_BUF_USED))
    # Some uvcvideo versions leave bytesused=0 for mmap; fall back to the full
    # buffer length so we still copy a complete frame.
    copybytes = used > 0 ? min(used, bufs[idx].length) : bufs[idx].length
    return (true, idx, bufs[idx].start, copybytes, rev)
end

function _grab_valid_frame(fd::Int32, bufs::Vector{MmapBuffer},
                           bufreq::Vector{UInt8}, width::Int, height::Int,
                           n_warmup::Int, timeout_ms::Int)
    nbytes = width * height * 2
    last_frame = zeros(UInt16, width * height)
    got = Ref(false)
    debug = get(ENV, "LEPTON_DEBUG", "") == "1"
    # n_warmup == 0 means "grab a single frame" (used by streaming).
    total_reads = max(n_warmup, 1)
    require_valid = n_warmup > 0
    for i in 1:total_reads
        ok, idx, ptr, copybytes, rev = _dqbuf(fd, bufs, bufreq, timeout_ms)
        if !ok
            debug && @printf("  [%2d] no buffer (revents=0x%04x)\n", i, UInt16(rev))
            continue
        end
        # Copy the frame out before re-queuing the buffer.
        n = min(copybytes, nbytes) ÷ 2
        src = reinterpret(UInt16, unsafe_wrap(Array, Ptr{UInt8}(ptr), n * 2))
        copyto!(last_frame, 1, src, 1, n)
        mx = maximum(last_frame)
        debug && @printf("  [%2d] idx=%d copybytes=%d max=%d\n", i, idx, copybytes, mx)
        # Re-queue this buffer.
        fill!(bufreq, 0)
        put32!(bufreq, OFF_BUF_IDX,  UInt32(idx - 1))
        put32!(bufreq, OFF_BUF_TYPE, UInt32(V4L2_BUF_TYPE_VIDEO_CAPTURE))
        put32!(bufreq, OFF_BUF_MEM,  UInt32(V4L2_MEMORY_MMAP))
        xioctl(fd, VIDIOC_QBUF, pointer(bufreq))

        # A valid radiometric frame has real (non-zero) variation.
        if mx > 0
            got[] = true
        end
    end
    if require_valid && !got[]
        error("No valid frame captured after $n_warmup reads")
    end

    # Reshape row-major V4L2 data (height rows x width cols) into M[row, col].
    M = permutedims(reshape(last_frame, width, height))  # height × width
    n_img = width == 80 ? 60 : (width == 160 ? 120 : max(1, height - 3))
    image = M[1:n_img, :]
    tele0 = vec(M[n_img + 1, :])  # first telemetry row (80 words)
    return image, tele0, width, height
end

"""
    stream(f, dev="/dev/video0"; n_warmup=25, timeout_ms=2000, verbose=true)

Open the Lepton once and call `f(image, telemetry_row0, width, height)` for
every captured frame. Press Ctrl+C to stop. This avoids the open/warmup/close
overhead of repeated `capture()` calls and runs at the camera's native frame
rate (~9 fps for Lepton 2.x).
"""
function stream(f::Function, dev::AbstractString="/dev/video0";
                n_warmup::Int=25, timeout_ms::Int=2000, verbose::Bool=true)
    fd = ccall((:open, LIBC), Int32, (Ptr{UInt8}, Int32, UInt32),
               pointer(Vector{UInt8}(codeunits(dev * "\0"))),
               O_RDWR | O_NONBLOCK, UInt32(0))
    fd == -1 && error("open($dev) failed: errno=$(errno())")
    try
        bufs, bufreq, width, height = _setup_capture(fd; verbose=verbose)
        try
            # Warmup.
            _grab_valid_frame(fd, bufs, bufreq, width, height,
                              n_warmup, timeout_ms)
            # Stream loop.
            while true
                frame = _grab_valid_frame(fd, bufs, bufreq, width, height,
                                          0, timeout_ms)
                f(frame...)
            end
        catch e
            if e isa InterruptException
                println("\nStopped by user.")
            else
                rethrow(e)
            end
        finally
            _teardown_capture(fd, bufs)
        end
    finally
        ccall((:close, LIBC), Int32, (Int32,), fd)
    end
end
