module ThermalControl

using Printf, Match, Dates

include("Lepton2/Lepton2.jl")
using .Lepton2

include("logging.jl")
include("args.jl")
include("hbridge.jl")

import CImGui as ig, ModernGL, GLFW
import CImGui.CSyntax: @c, @cstatic
import ImPlot
import NativeFileDialog

include("settings.jl")

include("globalstate.jl")

include("elements.jl")

function (@main)(ARGS)
    parsed = parse_commandline()
    if parsed["debug"]
        ENV["JULIA_DEBUG"] = ThermalControl
    end

    @debug "Start Main"

    if Threads.nthreads() < 2
        @warn "ThermalControl is best run with at least 2 Julia threads (e.g. JULIA_NUM_THREADS=2 julia ...). Camera I/O is blocking and may freeze the GUI on a single thread."
    end

    ## Initialize CImGui
    ig.set_backend(:GlfwOpenGL3)

    ctx = ig.CreateContext()

    install_settings_handler!()

    io = ig.GetIO()
    io.ConfigDpiScaleFonts = true
    io.ConfigDpiScaleViewports = true
    io.ConfigFlags = unsafe_load(io.ConfigFlags) | ig.lib.ImGuiConfigFlags_DockingEnable
    io.ConfigFlags = unsafe_load(io.ConfigFlags) | ig.lib.ImGuiConfigFlags_ViewportsEnable
    style = ig.GetStyle()
    p_ctx = ImPlot.CreateContext()

    ## Add Icon fonts
    fonts = unsafe_load(ig.GetIO().Fonts)
    default_font = ig.AddFontDefault(fonts)
    UI.fontawesome = ig.AddFontFromFileTTF(fonts, joinpath(@__DIR__, "..", "fonts", "Font Awesome 7 Free-Regular-400.otf"), 16)
    @assert default_font != C_NULL
    @assert UI.fontawesome != C_NULL

    @debug "Rendering"
    ig.render(ctx; window_size=(100, 100), window_title="ThermalControl", on_exit=() -> begin
        sync_state_to_settings!()
        stop_camera()
        disconnect_arduino()
        if UI.tex_id != 0
            id = Ref{UInt32}(UI.tex_id)
            ModernGL.glDeleteTextures(1, id)
            UI.tex_id = 0
        end
        ImPlot.DestroyContext(p_ctx)
    end) do
        UI.WINSCALE = ig.GetWindowDpiScale()

        @cstatic first_frame = true begin
            if first_frame
                win = ig._current_window(Val{:GlfwOpenGL3}())
                GLFW.HideWindow(win)
                sync_settings_to_state!()
            end
            first_frame = false
        end

        @cstatic exit_bool = true begin
            if !exit_bool
                return :imgui_exit_loop
            end
            @c ig.Begin("ThermalControl", &exit_bool,
                ig.ImGuiWindowFlags_MenuBar |
                ig.ImGuiWindowFlags_NoCollapse )
        end

        @debug_once "Menu"
        menubar()
        commandcenter()
        sync_state_to_settings!()

        ig.End()
    end

end
end # module ThermalControl
