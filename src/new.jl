# `lia new NAME`: project skeleton (like `lein new`).

const NEW_USAGE = "usage: lia new NAME\n"

"A fresh random (version 4) UUID, without the UUIDs stdlib."
function _uuid4()
    u = rand(UInt128)
    u &= ~(UInt128(0xf) << 76); u |= UInt128(0x4) << 76      # version 4
    u &= ~(UInt128(0x3) << 62); u |= UInt128(0x2) << 62      # variant 10
    string(Base.UUID(u))
end

"`lia new NAME`: creates `NAME/` with Project.toml, src/main.lia, README.md and .gitignore."
function new_main(args::AbstractVector{<:AbstractString})
    length(args) == 1 || (print(stderr, NEW_USAGE); return 2)
    name = args[1]
    if !occursin(r"^[A-Za-z][A-Za-z0-9_-]*\z", name)
        println(stderr, "lia new: invalid project name: ", repr(name),
                " (letters, digits, - and _; must start with a letter)")
        return 2
    end
    if ispath(name) && !(isdir(name) && isempty(readdir(name)))
        println(stderr, "lia new: ", name, " already exists and is not an empty directory")
        return 1
    end
    mkpath(joinpath(name, "src"))
    write(joinpath(name, "Project.toml"), "name = \"$name\"\nuuid = \"$(_uuid4())\"\nversion = \"0.1.0\"\n")
    write(joinpath(name, "src", "main.lia"), """
        (defn main []
          (println "Hello from $name"))

        (main)
        """)
    write(joinpath(name, "README.md"), """
        # $name

        A Lia project.

        ```
        lia src/main.lia
        ```

        Packages: `(lia--add "Name")` adds to this project's `Project.toml`.
        """)
    write(joinpath(name, ".gitignore"), "Manifest.toml\n*.jl.cache\n")
    println("created ", name, "; run: cd ", name, " && lia src/main.lia")
    return 0
end
