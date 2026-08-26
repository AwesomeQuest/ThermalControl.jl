function menubar()
    if ig.BeginMenuBar()
        if ig.BeginMenu("File")
            if ig.MenuItem("Exit")
                exit()
            end
            ig.EndMenu()
        end
        ig.EndMenuBar()
    end
end
