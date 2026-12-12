"""Repository rule that auto-discovers a local ROS 2 installation across OSes."""

def _detect_os(repository_ctx):
    os_name = repository_ctx.os.name.lower()
    if "windows" in os_name:
        return "windows"
    if "mac" in os_name or "darwin" in os_name:
        return "macos"
    return "linux"

def _resolve_install_dir(repository_ctx, target_os):
    install_dir = repository_ctx.attr.install_dir
    if not install_dir:
        install_dir = repository_ctx.getenv("ROS2_INSTALL_DIR") or ""
    if not install_dir:
        ament_prefix = repository_ctx.getenv("AMENT_PREFIX_PATH") or ""
        if ament_prefix:
            sep = ";" if target_os == "windows" else ":"
            parts = [p.strip() for p in ament_prefix.split(sep) if p.strip()]
            for p in parts:
                if repository_ctx.path(p).exists:
                    install_dir = p
                    break
            if not install_dir and parts:
                install_dir = parts[0]
    if not install_dir:
        fail(
            "ROS 2 installation directory not found. " +
            "Set the ROS2_INSTALL_DIR environment variable (e.g. ROS2_INSTALL_DIR=C:\\pixi_ws on Windows " +
            "or ROS2_INSTALL_DIR=/opt/ros/humble on Linux) or pass install_dir to ros2.configure() in MODULE.bazel.",
        )

    install_path = repository_ctx.path(install_dir)
    if not install_path.exists:
        fail("ROS 2 installation directory does not exist: {}".format(install_dir))
    return install_dir, install_path

def _parse_exported_deps(cmake_content):
    """Extract package names from ament_cmake_export_dependencies-extras.cmake."""
    deps = []
    marker = 'set(_exported_dependencies "'
    idx = cmake_content.find(marker)
    if idx != -1:
        start = idx + len(marker)
        end = cmake_content.find('"', start)
        if end != -1:
            raw = cmake_content[start:end]
            for item in raw.split(";"):
                item = item.strip()
                if item:
                    deps.append(item)
    return deps

def _parse_export_cmake_link_deps(cmake_content):
    """Extract package names from INTERFACE_LINK_LIBRARIES \"pkg::target;...\" in *Export.cmake."""
    deps = []
    search_pos = 0
    marker = 'INTERFACE_LINK_LIBRARIES "'
    for _ in range(256):
        idx = cmake_content.find(marker, search_pos)
        if idx == -1:
            break
        start = idx + len(marker)
        end = cmake_content.find('"', start)
        if end == -1:
            break
        raw = cmake_content[start:end]
        for item in raw.split(";"):
            item = item.strip()
            if "::" in item:
                pkg = item.split("::")[0]
                if pkg and not pkg.startswith("$<"):
                    deps.append(pkg)
        search_pos = end + 1
    return deps

def _parse_cmake_lib_stems(cmake_content, target_os):
    """Extract library file stems from *Export-*.cmake or ament_cmake_export_libraries-extras.cmake."""
    stems = []
    exts = [".lib"] if target_os == "windows" else ([".dylib", ".a"] if target_os == "macos" else [".so", ".a"])
    for token in cmake_content.replace("\r", " ").replace("\n", " ").replace('"', " ").replace(";", " ").replace(")", " ").split(" "):
        lower = token.lower()
        base = token.replace("\\", "/").split("/")[-1]
        matched = False
        for ext in exts:
            if lower.endswith(ext):
                stem = base[:-len(ext)]
                if target_os != "windows" and stem.startswith("lib"):
                    stem = stem[3:]
                if stem:
                    stems.append(stem)
                matched = True
                break
        if not matched and target_os == "linux" and ".so." in lower:
            so_idx = base.lower().find(".so.")
            stem = base[:so_idx]
            if stem.startswith("lib"):
                stem = stem[3:]
            if stem:
                stems.append(stem)
    return stems

def _parse_ament_exported_libs(cmake_content, target_os):
    """Extract bare or path library stems from set(_exported_libraries / _exported_library_names)."""
    stems = []
    skip_keywords = {"debug": True, "optimized": True, "general": True}
    for marker in ['set(_exported_libraries "', 'set(_exported_library_names "']:
        idx = cmake_content.find(marker)
        if idx == -1:
            continue
        start = idx + len(marker)
        end = cmake_content.find('"', start)
        if end == -1:
            continue
        for item in cmake_content[start:end].split(";"):
            item = item.strip()
            if not item or item.startswith("-") or item in skip_keywords:
                continue
            if marker.startswith('set(_exported_library_names') and ":" in item:
                item = item.split(":")[0].strip()
            base = item.replace("\\", "/").split("/")[-1]
            lower = base.lower()
            if target_os == "windows" and lower.endswith(".lib"):
                stem = base[:-4]
            elif target_os == "macos" and lower.endswith(".dylib"):
                stem = base[:-6]
            elif target_os == "linux" and ".so." in lower:
                stem = base[:lower.find(".so.")]
            elif target_os == "linux" and lower.endswith(".so"):
                stem = base[:-3]
            elif target_os != "windows" and lower.endswith(".a"):
                stem = base[:-2]
            else:
                stem = base
            if target_os != "windows" and stem.startswith("lib"):
                stem = stem[3:]
            if stem:
                stems.append(stem)
    return stems

def _sanitize_target_name(name):
    out = name
    for ch in [".", "+", "-", " "]:
        out = out.replace(ch, "_")
    return out

def _collect_libs(repository_ctx, lib_path, bin_path, target_os):
    """Scan lib/ and bin/ once and return normalized library entries."""
    dll_map = {}
    if target_os == "windows" and bin_path.exists:
        for entry in bin_path.readdir():
            fname = entry.basename
            if fname.lower().endswith(".dll"):
                stem = fname[:-4]
                dll_map[stem.lower()] = fname

    libs = []
    if not lib_path.exists:
        return libs

    shared_stems = {}
    static_candidates = []
    for entry in lib_path.readdir():
        fname = entry.basename
        lower = fname.lower()
        if target_os == "windows":
            if not lower.endswith(".lib"):
                continue
            stem = fname[:-4]
            if stem.lower().endswith("__rosidl_generator_py"):
                continue
            dll_name = dll_map.get(stem.lower(), "")
            libs.append(struct(
                stem = stem,
                lib_file = "lib/" + fname,
                dll_file = ("bin/" + dll_name) if dll_name else "",
                is_shared = bool(dll_name),
            ))
        elif target_os == "macos":
            if not fname.startswith("lib"):
                continue
            if lower.endswith(".dylib"):
                stem = fname[3:-6]
                if stem.endswith("__rosidl_generator_py"):
                    continue
                shared_stems[stem] = True
                libs.append(struct(
                    stem = stem,
                    lib_file = "lib/" + fname,
                    dll_file = "",
                    is_shared = True,
                ))
            elif lower.endswith(".a"):
                stem = fname[3:-2]
                if stem.endswith("__rosidl_generator_py"):
                    continue
                static_candidates.append(struct(
                    stem = stem,
                    lib_file = "lib/" + fname,
                    dll_file = "",
                    is_shared = False,
                ))
        else:
            if not fname.startswith("lib"):
                continue
            if lower.endswith(".so"):
                stem = fname[3:-3]
                if stem.endswith("__rosidl_generator_py"):
                    continue
                shared_stems[stem] = True
                libs.append(struct(
                    stem = stem,
                    lib_file = "lib/" + fname,
                    dll_file = "",
                    is_shared = True,
                ))
            elif lower.endswith(".a"):
                stem = fname[3:-2]
                if stem.endswith("__rosidl_generator_py"):
                    continue
                static_candidates.append(struct(
                    stem = stem,
                    lib_file = "lib/" + fname,
                    dll_file = "",
                    is_shared = False,
                ))

    for lib in static_candidates:
        if lib.stem not in shared_stems:
            libs.append(lib)
    return libs

def _ros2_local_repository_impl(repository_ctx):
    target_os = _detect_os(repository_ctx)
    install_dir_raw, install_path = _resolve_install_dir(repository_ctx, target_os)
    install_dir_posix = str(install_path).replace("\\", "/")

    include_path = install_path.get_child("include")
    share_path = install_path.get_child("share")
    bin_path = install_path.get_child("bin")

    # Windows ROS 2 (pixi / official zip) may use Lib/ or lib/
    lib_path = install_path.get_child("lib")
    if target_os == "windows":
        cap_lib = install_path.get_child("Lib")
        if cap_lib.exists:
            lib_path = cap_lib

    if include_path.exists:
        repository_ctx.symlink(include_path, "include")
    if lib_path.exists:
        repository_ctx.symlink(lib_path, "lib")
    if bin_path.exists:
        repository_ctx.symlink(bin_path, "bin")
    if share_path.exists:
        repository_ctx.symlink(share_path, "share")

    # Discover all installed ROS 2 packages via ament resource index
    packages = []
    pkg_set = {}
    pkg_index_dir = share_path.get_child("ament_index").get_child("resource_index").get_child("packages")
    if pkg_index_dir.exists:
        for entry in pkg_index_dir.readdir():
            name = entry.basename
            if name and name not in pkg_set:
                pkg_set[name] = True
                packages.append(name)

    # Also discover all non-ament C++ libraries present in include/ (e.g. fastcdr, fastrtps, CycloneDDS, etc.)
    include_subdirs = {}
    if include_path.exists:
        for entry in include_path.readdir():
            if not entry.is_dir:
                continue
            name = entry.basename
            include_subdirs[name] = True
            if name not in pkg_set and not name.startswith("."):
                pkg_set[name] = True
                packages.append(name)

    packages = sorted(packages)

    # Scan libraries once
    all_libs = _collect_libs(repository_ctx, lib_path, bin_path, target_os)
    lib_by_lower_stem = {}
    for lib in all_libs:
        lib_by_lower_stem[lib.stem.lower()] = lib

    # Index libraries by exact stem, prefix before "__", versioned stem, and CMake export metadata
    libs_by_pkg = {}
    for lib in all_libs:
        stem = lib.stem
        if stem in pkg_set:
            libs_by_pkg.setdefault(stem, []).append(lib)
        elif "__" in stem:
            prefix = stem.split("__")[0]
            if prefix in pkg_set:
                libs_by_pkg.setdefault(prefix, []).append(lib)
        elif "-" in stem:
            prefix = stem.split("-")[0]
            if prefix in pkg_set:
                libs_by_pkg.setdefault(prefix, []).append(lib)

    # Parse CMake export files to bind vendor / non-standard library names (e.g. libyaml_vendor -> yaml)
    for pkg in packages:
        pkg_cmake_dir = share_path.get_child(pkg).get_child("cmake")
        if not pkg_cmake_dir.exists:
            continue
        existing = {l.stem.lower(): True for l in libs_by_pkg.get(pkg, [])}
        for entry in pkg_cmake_dir.readdir():
            fname = entry.basename
            if fname == "ament_cmake_export_libraries-extras.cmake":
                content = repository_ctx.read(entry)
                stems = _parse_ament_exported_libs(content, target_os) + _parse_cmake_lib_stems(content, target_os)
                for stem in stems:
                    key = stem.lower()
                    if key in lib_by_lower_stem and key not in existing:
                        existing[key] = True
                        libs_by_pkg.setdefault(pkg, []).append(lib_by_lower_stem[key])
            elif fname.endswith(".cmake") and "Export-" in fname:
                content = repository_ctx.read(entry)
                for stem in _parse_cmake_lib_stems(content, target_os):
                    key = stem.lower()
                    if key in lib_by_lower_stem and key not in existing:
                        existing[key] = True
                        libs_by_pkg.setdefault(pkg, []).append(lib_by_lower_stem[key])

    # Generate BUILD.bazel
    build_lines = [
        'load("@rules_cc//cc:defs.bzl", "cc_import", "cc_library")',
        "",
        'package(default_visibility = ["//visibility:public"])',
        "",
    ]

    # Emit cc_import targets for all matched libraries (deduplicated)
    emitted_imports = {}
    for pkg in packages:
        for lib in libs_by_pkg.get(pkg, []):
            imp_name = "_imp_" + _sanitize_target_name(lib.stem)
            if imp_name in emitted_imports:
                continue
            emitted_imports[imp_name] = True
            build_lines.append("cc_import(")
            build_lines.append('    name = "{}",'.format(imp_name))
            if target_os == "windows":
                if lib.is_shared:
                    build_lines.append('    interface_library = "{}",'.format(lib.lib_file))
                    build_lines.append('    shared_library = "{}",'.format(lib.dll_file))
                else:
                    build_lines.append('    static_library = "{}",'.format(lib.lib_file))
            elif lib.is_shared:
                build_lines.append('    shared_library = "{}",'.format(lib.lib_file))
            else:
                build_lines.append('    static_library = "{}",'.format(lib.lib_file))
            build_lines.append(")")
            build_lines.append("")

    # Emit cc_library for each ROS 2 package
    for pkg in packages:
        pkg_cmake_dir = share_path.get_child(pkg).get_child("cmake")
        dep_set = {}
        if pkg_cmake_dir.exists:
            deps_cmake = pkg_cmake_dir.get_child("ament_cmake_export_dependencies-extras.cmake")
            if deps_cmake.exists:
                for d in _parse_exported_deps(repository_ctx.read(deps_cmake)):
                    if d in pkg_set and d != pkg:
                        dep_set[d] = True
            for entry in pkg_cmake_dir.readdir():
                if entry.basename.endswith("Export.cmake"):
                    for d in _parse_export_cmake_link_deps(repository_ctx.read(entry)):
                        if d in pkg_set and d != pkg:
                            dep_set[d] = True

        # Build includes list
        includes = []
        hdr_globs = []
        if pkg in include_subdirs:
            includes.append("include/" + pkg)
            hdr_globs.append("include/" + pkg + "/**")
        includes.append("include")

        # Build deps list (own cc_import targets + transitive ROS 2 package deps)
        deps = []
        for lib in libs_by_pkg.get(pkg, []):
            deps.append(":_imp_" + _sanitize_target_name(lib.stem))
        for d in sorted(dep_set.keys()):
            deps.append(":" + d)

        build_lines.append("cc_library(")
        build_lines.append('    name = "{}",'.format(pkg))
        if hdr_globs:
            build_lines.append('    hdrs = glob({}, allow_empty = True),'.format(repr(hdr_globs)))
        build_lines.append("    includes = {},".format(repr(includes)))
        if target_os == "windows":
            pkg_defines = ["_SILENCE_ALL_CXX17_DEPRECATION_WARNINGS"]
            if pkg == "fastcdr":
                pkg_defines.extend(["FASTCDR_DYN_LINK", "EPROSIMA_ALL_NO_LIB"])
            elif pkg == "fastrtps":
                pkg_defines.extend(["FASTRTPS_DYN_LINK", "EPROSIMA_ALL_NO_LIB"])
            elif pkg == "fastdds":
                pkg_defines.extend(["FASTDDS_DYN_LINK", "EPROSIMA_ALL_NO_LIB"])
            build_lines.append("    defines = {},".format(repr(pkg_defines)))
        if deps:
            build_lines.append("    deps = {},".format(repr(deps)))
        build_lines.append(")")
        build_lines.append("")

    # Runtime files (DLLs on Windows, shared libs on POSIX)
    if target_os == "windows":
        build_lines.append("filegroup(")
        build_lines.append('    name = "runtime_libs",')
        build_lines.append('    srcs = glob(["bin/*.dll"], allow_empty = True),')
        build_lines.append(")")
    elif target_os == "macos":
        build_lines.append("filegroup(")
        build_lines.append('    name = "runtime_libs",')
        build_lines.append('    srcs = glob(["lib/*.dylib"], allow_empty = True),')
        build_lines.append(")")
    else:
        build_lines.append("filegroup(")
        build_lines.append('    name = "runtime_libs",')
        build_lines.append('    srcs = glob(["lib/*.so*"], allow_empty = True),')
        build_lines.append(")")
    build_lines.append("")

    repository_ctx.file("BUILD.bazel", "\n".join(build_lines))

    # Auto-discover runtime library search directories (bin, opt/*/bin, pixi/conda envs, etc.)
    runtime_dirs = []
    if target_os == "windows":
        candidates = [
            bin_path,
            install_path.get_child("Library").get_child("bin"),
            install_path.get_child(".pixi").get_child("envs").get_child("default").get_child("Library").get_child("bin"),
            install_path.get_child(".pixi").get_child("envs").get_child("default").get_child("bin"),
            install_path.get_child(".pixi").get_child("envs").get_child("default"),
        ]
        opt_path = install_path.get_child("opt")
        if opt_path.exists:
            for entry in opt_path.readdir():
                opt_bin = entry.get_child("bin")
                if opt_bin.exists:
                    candidates.append(opt_bin)
        for c in candidates:
            if c.exists:
                s = str(c).replace("\\", "/")
                if s not in runtime_dirs:
                    runtime_dirs.append(s)
    else:
        candidates = [
            lib_path,
            install_path.get_child(".pixi").get_child("envs").get_child("default").get_child("lib"),
        ]
        opt_path = install_path.get_child("opt")
        if opt_path.exists:
            for entry in opt_path.readdir():
                opt_lib = entry.get_child("lib")
                if opt_lib.exists:
                    candidates.append(opt_lib)
        lib_env_name = "DYLD_LIBRARY_PATH" if target_os == "macos" else "LD_LIBRARY_PATH"
        env_lib_paths = repository_ctx.getenv(lib_env_name) or ""
        for p in env_lib_paths.split(":"):
            p = p.strip()
            if p and p not in runtime_dirs:
                runtime_dirs.append(p)
        for c in candidates:
            if c.exists:
                s = str(c).replace("\\", "/")
                if s not in runtime_dirs:
                    runtime_dirs.append(s)

    # Auto-discover Python interpreter and PYTHONPATH for rosidl code generation
    python_exe = ""
    python_paths = []
    if target_os == "windows":
        py_candidates = [
            install_path.get_child(".pixi").get_child("envs").get_child("default").get_child("python.exe"),
            install_path.get_child("python.exe"),
        ]
        for c in py_candidates:
            if c.exists:
                python_exe = str(c).replace("\\", "/")
                break
        if not python_exe:
            found_py = repository_ctx.which("python")
            if found_py:
                python_exe = str(found_py).replace("\\", "/")

        env_py_paths = repository_ctx.getenv("PYTHONPATH") or ""
        for p in env_py_paths.split(";"):
            p = p.strip().replace("\\", "/")
            if p and p not in python_paths:
                python_paths.append(p)
        py_dir_candidates = [
            lib_path.get_child("site-packages"),
            install_path.get_child(".pixi").get_child("envs").get_child("default").get_child("Lib").get_child("site-packages"),
        ]
        for c in py_dir_candidates:
            if c.exists:
                s = str(c).replace("\\", "/")
                if s not in python_paths:
                    python_paths.append(s)
    else:
        py_candidates = [
            install_path.get_child(".pixi").get_child("envs").get_child("default").get_child("bin").get_child("python3"),
        ]
        for c in py_candidates:
            if c.exists:
                python_exe = str(c).replace("\\", "/")
                break
        if not python_exe:
            found_py = repository_ctx.which("python3")
            if found_py:
                python_exe = str(found_py).replace("\\", "/")

        env_py_paths = repository_ctx.getenv("PYTHONPATH") or ""
        for p in env_py_paths.split(":"):
            p = p.strip()
            if p and p not in python_paths:
                python_paths.append(p)
        if lib_path.exists:
            for entry in lib_path.readdir():
                if entry.basename.startswith("python3"):
                    for sub in ["site-packages", "dist-packages"]:
                        sp = entry.get_child(sub)
                        if sp.exists:
                            s = str(sp).replace("\\", "/")
                            if s not in python_paths:
                                python_paths.append(s)
        local_lib = install_path.get_child("local").get_child("lib")
        if local_lib.exists:
            for entry in local_lib.readdir():
                if entry.basename.startswith("python3"):
                    for sub in ["dist-packages", "site-packages"]:
                        sp = entry.get_child(sub)
                        if sp.exists:
                            s = str(sp).replace("\\", "/")
                            if s not in python_paths:
                                python_paths.append(s)

    # Generate config.bzl for rules_ros2 macros to consume
    bin_dir_str = str(bin_path).replace("\\", "/") if bin_path.exists else ""
    lib_dir_str = str(lib_path).replace("\\", "/") if lib_path.exists else ""
    config_lines = [
        '"""Auto-discovered ROS 2 installation metadata."""',
        "",
        "ROS2_OS = {}".format(repr(target_os)),
        "ROS2_INSTALL_DIR = {}".format(repr(install_dir_posix)),
        "ROS2_INSTALL_DIR_RAW = {}".format(repr(install_dir_raw)),
        "ROS2_BIN_DIR = {}".format(repr(bin_dir_str)),
        "ROS2_LIB_DIR = {}".format(repr(lib_dir_str)),
        "ROS2_RUNTIME_DIRS = {}".format(repr(runtime_dirs)),
        "ROS2_PYTHON = {}".format(repr(python_exe)),
        "ROS2_PYTHONPATH = {}".format(repr(python_paths)),
        "ROS2_PACKAGES = {}".format(repr(packages)),
        "",
    ]
    repository_ctx.file("config.bzl", "\n".join(config_lines))

ros2_local_repository = repository_rule(
    implementation = _ros2_local_repository_impl,
    attrs = {
        "install_dir": attr.string(
            default = "",
            doc = "Optional explicit ROS 2 installation directory.",
        ),
    },
    environ = [
        "ROS2_INSTALL_DIR",
        "AMENT_PREFIX_PATH",
        "PYTHONPATH",
        "LD_LIBRARY_PATH",
        "DYLD_LIBRARY_PATH",
    ],
    local = True,
)
