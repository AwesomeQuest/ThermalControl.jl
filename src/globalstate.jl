function _input_buffer(s::String, n::Int)
    b = zeros(UInt8, n)
    bytes = Vector{UInt8}(s)
    len = min(length(bytes), n - 1)
    copyto!(b, 1, bytes, 1, len)
    return b
end

@kwdef mutable struct CameraState
    dev::String                     = "/dev/video0"
    running::Bool                   = false
    task::Union{Task,Nothing}       = nothing
    lock::ReentrantLock             = ReentrantLock()
    image::Union{Matrix{UInt16},Nothing}       = nothing
    rgb::Union{Array{UInt8,3},Nothing}         = nothing
    temps::Union{Matrix{Float64},Nothing}      = nothing
    telemetry::Union{Vector{UInt16},Nothing}   = nothing
    cal::Union{Lepton2.Calibration,Nothing}    = nothing
    error_msg::String               = ""
    overtemp::Bool                  = false
    overtemp_msg::String            = ""
    last_frame_time::Float64        = 0.0
    feed_lost::Bool                 = false
    feed_lost_msg::String           = ""
end

@kwdef mutable struct ArduinoState
    port::String                    = ""
    sp::Any                         = nothing
    connected::Bool                 = false
    last_duty::Int                  = 0
    last_status::Union{NamedTuple{(:percent, :freq, :top), Tuple{Int, Int, Int}},Nothing} = nothing
    lock::ReentrantLock             = ReentrantLock()
    comm_failed::Bool               = false
    comm_error_msg::String          = ""
end

@kwdef mutable struct ControlState
    enabled::Bool                   = false
    setpoint::Float64               = 25.0
    point::Union{Tuple{Int,Int},Nothing} = nothing   # (row, col) in native image
    Kp::Float64                     = 10.0
    Ki::Float64                     = 0.1
    Kd::Float64                     = 0.0
    reverse_polarity::Bool          = false
    deadband::Float64               = 0.05
    safety_max_temp::Float64        = 70.0
    cal_ref_temp::Float64           = 25.0
    cal_hot_ref_temp::Float64       = 50.0
    cal_manual_offset::Float64      = 0.0
    cal_manual_gain::Float64        = 1.0
    integral::Float64               = 0.0
    last_error::Float64             = 0.0
    output::Int                     = 0
    interval::Float64               = 0.1
    task::Union{Task,Nothing}       = nothing
    lock::ReentrantLock             = ReentrantLock()
    cal_path::String                = default_calibration_path()
    cal_path_buf::Vector{UInt8}     = _input_buffer(default_calibration_path(), 128)
    tuning::Bool                    = false
    tune_step_duty::Int             = 20
    tune_duration::Float64          = 30.0
    tune_lambda::Float64            = 5.0
    tune_task::Union{Task,Nothing}  = nothing
    temp_history::Vector{Tuple{Float64,Float64}} = Tuple{Float64,Float64}[]
end

@kwdef mutable struct UIConfig
    WINSCALE::Float32               = 1.0
    fontawesome::Ptr{ig.lib.ImFont} = C_NULL
    tex_id::UInt32                  = 0
    tex_size::Tuple{Int,Int}        = (0, 0)
    show_scale::Bool                = true
    upscale::Int                    = 8
end

@kwdef mutable struct LogWindow
    messages::Vector{String} = String[]
    auto_scroll::Bool        = true
end

function add_log!(lw::LogWindow, msg::String)
    push!(lw.messages, "[$(Dates.format(now(), "HH:MM:SS"))] $msg")
    if length(lw.messages) > 500
        deleteat!(lw.messages, 1:length(lw.messages)-500)
    end
end

const CAMERA_STATE = CameraState()
const ARDUINO_STATE = ArduinoState()
const CONTROL_STATE = ControlState()
const UI = UIConfig()
const LOG_WINDOW = LogWindow()
