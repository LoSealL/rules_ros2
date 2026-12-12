"""Cross-OS Bazel rules for ROS 2 Python (rclpy), ros2_package (ament_index overlay), and ros2_launch."""

load("@ros2//:config.bzl", "ROS2_INSTALL_DIR", "ROS2_OS", "ROS2_PYTHON", "ROS2_PYTHONPATH", "ROS2_RUNTIME_DIRS")

_ROS2_ENV_INHERIT = [
    "ROS_DOMAIN_ID",
    "RMW_IMPLEMENTATION",
    "ROS_LOCALHOST_ONLY",
    "ROS_AUTOMATIC_DISCOVERY_RANGE",
    "FASTRTPS_DEFAULT_PROFILES_FILE",
    "CYCLONEDDS_URI",
]

Ros2PackageInfo = provider(
    doc = "Metadata for a staged ROS 2 package ament_index overlay.",
    fields = {
        "package_name": "ROS 2 package name.",
        "overlay_short_path": "Runfiles-relative path to the staged ament prefix overlay directory.",
        "overlay_files": "Depset of all staged overlay files.",
    },
)

def _merge_runfiles(ctx, direct_files, deps):
    runfiles = ctx.runfiles(files = direct_files)
    for dep in deps:
        if DefaultInfo in dep:
            runfiles = runfiles.merge(dep[DefaultInfo].default_runfiles)
            runfiles = runfiles.merge(ctx.runfiles(transitive_files = dep[DefaultInfo].files))
    return runfiles

def _collect_overlay_paths(targets):
    overlay_paths = []
    for dep in targets:
        if Ros2PackageInfo in dep:
            p = dep[Ros2PackageInfo].overlay_short_path
            if p not in overlay_paths:
                overlay_paths.append(p)
    return overlay_paths

def _write_ros2_launcher(ctx, cmd_win, cmd_posix, overlay_paths = []):
    if not ROS2_PYTHON:
        fail("Python interpreter was not found in ROS2_INSTALL_DIR.")

    is_win = ROS2_OS == "windows"
    ws = ctx.workspace_name
    launcher = ctx.actions.declare_file(ctx.label.name + (".cmd" if is_win else ".sh"))

    if is_win:
        install_win = ROS2_INSTALL_DIR.replace("/", "\\")
        rt_dirs = ";".join([d.replace("/", "\\") for d in ROS2_RUNTIME_DIRS])
        py_paths = ";".join([p.replace("/", "\\") for p in ROS2_PYTHONPATH])
        overlay_win = ";".join(["%_RUNFILES_ROOT%\\" + p.replace("/", "\\") for p in overlay_paths])

        lines = [
            "@echo off",
            "setlocal",
            'set "_RUNFILES_ROOT=%CD%"',
            'if defined TEST_SRCDIR if exist "%TEST_SRCDIR%\\{ws}" set "_RUNFILES_ROOT=%TEST_SRCDIR%\\{ws}"'.format(ws = ws),
            'if defined RUNFILES_DIR if exist "%RUNFILES_DIR%\\{ws}" set "_RUNFILES_ROOT=%RUNFILES_DIR%\\{ws}"'.format(ws = ws),
            'if exist "%~f0.runfiles\\{ws}" ('.format(ws = ws),
            '  set "_RUNFILES_ROOT=%~f0.runfiles\\{ws}"'.format(ws = ws),
            '  set "RUNFILES_DIR=%~f0.runfiles"',
            ")",
        ]
        if overlay_win:
            lines.append(
                'if defined AMENT_PREFIX_PATH (set "AMENT_PREFIX_PATH={ov};%AMENT_PREFIX_PATH%;{inst}") else (set "AMENT_PREFIX_PATH={ov};{inst}")'.format(
                    ov = overlay_win,
                    inst = install_win,
                ),
            )
        else:
            lines.append(
                'if defined AMENT_PREFIX_PATH (set "AMENT_PREFIX_PATH=%AMENT_PREFIX_PATH%;{inst}") else (set "AMENT_PREFIX_PATH={inst}")'.format(
                    inst = install_win,
                ),
            )
        if rt_dirs:
            lines.append('set "PATH={rt};%PATH%"'.format(rt = rt_dirs))
        py_prefix = "%_RUNFILES_ROOT%;" + py_paths if py_paths else "%_RUNFILES_ROOT%"
        lines.append(
            'if defined PYTHONPATH (set "PYTHONPATH={pre};%PYTHONPATH%") else (set "PYTHONPATH={pre}")'.format(
                pre = py_prefix,
            ),
        )
        lines.append(cmd_win)
        lines.append("exit /b %ERRORLEVEL%")
        lines.append("")
        content = "\r\n".join(lines)
    else:
        rt_dirs = ":".join(ROS2_RUNTIME_DIRS)
        py_paths = ":".join(ROS2_PYTHONPATH)
        lib_var = "DYLD_LIBRARY_PATH" if ROS2_OS == "macos" else "LD_LIBRARY_PATH"

        lines = [
            "#!/usr/bin/env bash",
            "set -euo pipefail",
            '_SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"',
            '_SCRIPT_PATH="${_SCRIPT_DIR}/$(basename "$0")"',
            'if [[ -d "${{_SCRIPT_PATH}}.runfiles/{ws}" ]]; then'.format(ws = ws),
            '  _RUNFILES_ROOT="${{_SCRIPT_PATH}}.runfiles/{ws}"'.format(ws = ws),
            '  export RUNFILES_DIR="${_SCRIPT_PATH}.runfiles"',
            'elif [[ -n "${{RUNFILES_DIR:-}}" && -d "${{RUNFILES_DIR}}/{ws}" ]]; then'.format(ws = ws),
            '  _RUNFILES_ROOT="${{RUNFILES_DIR}}/{ws}"'.format(ws = ws),
            'elif [[ -n "${{TEST_SRCDIR:-}}" && -d "${{TEST_SRCDIR}}/{ws}" ]]; then'.format(ws = ws),
            '  _RUNFILES_ROOT="${{TEST_SRCDIR}}/{ws}"'.format(ws = ws),
            "else",
            '  _RUNFILES_ROOT="$PWD"',
            "fi",
        ]
        if overlay_paths:
            ov_expr = ":".join(["${_RUNFILES_ROOT}/" + p for p in overlay_paths])
            lines.append(
                'export AMENT_PREFIX_PATH="{ov}${{AMENT_PREFIX_PATH:+:${{AMENT_PREFIX_PATH}}}}:{inst}"'.format(
                    ov = ov_expr,
                    inst = ROS2_INSTALL_DIR,
                ),
            )
        else:
            lines.append(
                'export AMENT_PREFIX_PATH="${{AMENT_PREFIX_PATH:+${{AMENT_PREFIX_PATH}}:}}{inst}"'.format(
                    inst = ROS2_INSTALL_DIR,
                ),
            )
        if rt_dirs:
            lines.append(
                'export {var}="{dirs}${{{var}:+:${{{var}}}}}"'.format(
                    var = lib_var,
                    dirs = rt_dirs,
                ),
            )
        py_prefix = "${_RUNFILES_ROOT}:" + py_paths if py_paths else "${_RUNFILES_ROOT}"
        lines.append(
            'export PYTHONPATH="{pre}${{PYTHONPATH:+:${{PYTHONPATH}}}}"'.format(
                pre = py_prefix,
            ),
        )
        lines.append(cmd_posix)
        lines.append("")
        content = "\n".join(lines)

    ctx.actions.write(
        output = launcher,
        content = content,
        is_executable = True,
    )
    return launcher

def _ros2_py_library_impl(ctx):
    direct = ctx.files.srcs + ctx.files.data
    transitive = [dep[DefaultInfo].files for dep in ctx.attr.deps if DefaultInfo in dep]
    runfiles = _merge_runfiles(ctx, direct, ctx.attr.deps)
    return [
        DefaultInfo(
            files = depset(direct, transitive = transitive),
            runfiles = runfiles,
        ),
    ]

ros2_py_library = rule(
    implementation = _ros2_py_library_impl,
    attrs = {
        "srcs": attr.label_list(allow_files = [".py"], default = []),
        "deps": attr.label_list(default = []),
        "data": attr.label_list(allow_files = True, default = []),
    },
)

def _ros2_py_exec_impl(ctx):
    main_file = ctx.file.main
    py_win = ROS2_PYTHON.replace("/", "\\")
    main_win = main_file.short_path.replace("/", "\\")
    cmd_win = '"{py}" "%_RUNFILES_ROOT%\\{main}" %*'.format(py = py_win, main = main_win)
    cmd_posix = 'exec "{py}" "${{_RUNFILES_ROOT}}/{main}" "$@"'.format(
        py = ROS2_PYTHON,
        main = main_file.short_path,
    )
    overlay_paths = _collect_overlay_paths(ctx.attr.deps)
    launcher = _write_ros2_launcher(ctx, cmd_win, cmd_posix, overlay_paths = overlay_paths)
    runfiles = _merge_runfiles(ctx, [main_file] + ctx.files.srcs + ctx.files.data, ctx.attr.deps)
    return [
        DefaultInfo(
            executable = launcher,
            runfiles = runfiles,
        ),
        RunEnvironmentInfo(
            environment = {},
            inherited_environment = _ROS2_ENV_INHERIT,
        ),
    ]

_PY_ATTRS = {
    "main": attr.label(allow_single_file = [".py"], mandatory = True),
    "srcs": attr.label_list(allow_files = [".py"], default = []),
    "deps": attr.label_list(default = []),
    "data": attr.label_list(allow_files = True, default = []),
}

ros2_py_binary = rule(
    implementation = _ros2_py_exec_impl,
    attrs = _PY_ATTRS,
    executable = True,
)

ros2_py_test = rule(
    implementation = _ros2_py_exec_impl,
    attrs = _PY_ATTRS,
    test = True,
)

def _ros2_package_impl(ctx):
    pkg = ctx.attr.package_name or ctx.label.name
    overlay_rel = ctx.label.name + "_ament_overlay"
    staged_files = []

    # 1. ament_index package marker: share/ament_index/resource_index/packages/<pkg>
    marker_suffix = "/share/ament_index/resource_index/packages/" + pkg
    marker = ctx.actions.declare_file(overlay_rel + marker_suffix)
    ctx.actions.write(output = marker, content = "")
    staged_files.append(marker)

    # 2. Nodes -> lib/<pkg>/<exe_basename>
    for target in ctx.attr.nodes:
        exe = target[DefaultInfo].files_to_run.executable
        if exe:
            dst = ctx.actions.declare_file("{}/lib/{}/{}".format(overlay_rel, pkg, exe.basename))
            ctx.actions.symlink(output = dst, target_file = exe, is_executable = True)
            staged_files.append(dst)

    # 3. Launch files -> share/<pkg>/launch/<basename>
    for f in ctx.files.launch_files:
        dst = ctx.actions.declare_file("{}/share/{}/launch/{}".format(overlay_rel, pkg, f.basename))
        ctx.actions.symlink(output = dst, target_file = f)
        staged_files.append(dst)

    # 4. Config files -> share/<pkg>/config/<basename>
    for f in ctx.files.config_files:
        dst = ctx.actions.declare_file("{}/share/{}/config/{}".format(overlay_rel, pkg, f.basename))
        ctx.actions.symlink(output = dst, target_file = f)
        staged_files.append(dst)

    # 5. package.xml -> share/<pkg>/package.xml
    if ctx.file.package_xml:
        dst = ctx.actions.declare_file("{}/share/{}/package.xml".format(overlay_rel, pkg))
        ctx.actions.symlink(output = dst, target_file = ctx.file.package_xml)
        staged_files.append(dst)

    overlay_short = marker.short_path[:-len(marker_suffix)]

    all_deps = list(ctx.attr.nodes) + list(ctx.attr.libs)
    runfiles = _merge_runfiles(ctx, staged_files, all_deps)
    transitive = [d[DefaultInfo].files for d in all_deps if DefaultInfo in d]

    return [
        DefaultInfo(
            files = depset(staged_files, transitive = transitive),
            runfiles = runfiles,
        ),
        Ros2PackageInfo(
            package_name = pkg,
            overlay_short_path = overlay_short,
            overlay_files = depset(staged_files),
        ),
    ]

ros2_package = rule(
    implementation = _ros2_package_impl,
    attrs = {
        "package_name": attr.string(default = ""),
        "nodes": attr.label_list(default = []),
        "libs": attr.label_list(default = []),
        "launch_files": attr.label_list(allow_files = True, default = []),
        "config_files": attr.label_list(allow_files = True, default = []),
        "package_xml": attr.label(allow_single_file = True, default = None),
    },
)

def _ros2_launch_impl(ctx):
    launch_file = ctx.file.launch_file
    py_entry = "import sys; from ros2cli.cli import main; sys.exit(main())"
    py_win = ROS2_PYTHON.replace("/", "\\")
    lf_win = launch_file.short_path.replace("/", "\\")
    cmd_win = '"{py}" -c "{entry}" launch "%_RUNFILES_ROOT%\\{lf}" %*'.format(
        py = py_win,
        entry = py_entry,
        lf = lf_win,
    )
    cmd_posix = 'exec "{py}" -c "{entry}" launch "${{_RUNFILES_ROOT}}/{lf}" "$@"'.format(
        py = ROS2_PYTHON,
        entry = py_entry,
        lf = launch_file.short_path,
    )
    overlay_paths = _collect_overlay_paths(list(ctx.attr.packages) + list(ctx.attr.deps))
    launcher = _write_ros2_launcher(ctx, cmd_win, cmd_posix, overlay_paths = overlay_paths)

    runfiles = _merge_runfiles(
        ctx,
        [launch_file] + ctx.files.data,
        list(ctx.attr.packages) + list(ctx.attr.deps),
    )

    return [
        DefaultInfo(
            executable = launcher,
            runfiles = runfiles,
        ),
        RunEnvironmentInfo(
            environment = {},
            inherited_environment = _ROS2_ENV_INHERIT,
        ),
    ]

ros2_launch = rule(
    implementation = _ros2_launch_impl,
    attrs = {
        "launch_file": attr.label(allow_single_file = [".py", ".xml", ".yaml"], mandatory = True),
        "packages": attr.label_list(providers = [Ros2PackageInfo], default = []),
        "deps": attr.label_list(default = []),
        "data": attr.label_list(allow_files = True, default = []),
    },
    executable = True,
)
