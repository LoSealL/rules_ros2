"""Bazel rule for ROS 2 .msg/.srv/.action IDL C/C++ code generation."""

load("@ros2//:config.bzl", "ROS2_INSTALL_DIR", "ROS2_OS", "ROS2_PYTHON", "ROS2_PYTHONPATH")

Ros2IdlInfo = provider(
    doc = "Transitive ROS 2 IDL metadata for cross-target Bazel interface dependencies.",
    fields = {
        "package_name": "ROS 2 package name for this interface target.",
        "idl_files": "Depset of generated .idl File objects.",
        "idl_entries": "Depset of 'pkg:path' strings for rosidl_gen.py --dep-idl.",
    },
)

def camel_to_snake(name):
    """Convert ROS 2 CamelCase interface name to snake_case (matches rosidl_cmake)."""
    out = []
    n = len(name)
    for i in range(n):
        c = name[i]
        if c.isupper():
            prev = name[i - 1] if i > 0 else ""
            if i > 0 and (prev.islower() or prev.isdigit() or (i + 1 < n and name[i + 1].islower())):
                out.append("_")
            out.append(c.lower())
        else:
            out.append(c)
    return "".join(out)

def _ros2_idl_generate_impl(ctx):
    pkg = ctx.attr.package_name or ctx.label.name
    base = ctx.attr.name + "_gen"

    hdrs = []
    srcs = []
    idl_files = []
    idl_entries = []

    # Shared visibility control headers generated once per package
    vis_suffix = "/gen_c/{}/msg/rosidl_generator_c__visibility_control.h".format(pkg)
    vis_headers = [
        base + vis_suffix,
        "{}/gen_cpp/{}/msg/rosidl_generator_cpp__visibility_control.hpp".format(base, pkg),
        "{}/ts_fastrtps_c/{}/msg/rosidl_typesupport_fastrtps_c__visibility_control.h".format(base, pkg),
        "{}/ts_fastrtps_cpp/{}/msg/rosidl_typesupport_fastrtps_cpp__visibility_control.h".format(base, pkg),
        "{}/ts_introspection_c/{}/msg/rosidl_typesupport_introspection_c__visibility_control.h".format(base, pkg),
    ]
    for path in vis_headers:
        hdrs.append(ctx.actions.declare_file(path))

    out_dir = hdrs[0].path[:-len(vis_suffix)]

    for f in ctx.files.srcs:
        fname = f.basename
        if fname.endswith(".msg"):
            subdir = "msg"
            stem = fname[:-4]
        elif fname.endswith(".srv"):
            subdir = "srv"
            stem = fname[:-4]
        elif fname.endswith(".action"):
            subdir = "action"
            stem = fname[:-7]
        else:
            fail("Unsupported ROS 2 interface file (expected .msg, .srv, or .action): " + fname)

        snake = camel_to_snake(stem)

        idl_file = ctx.actions.declare_file("{}/_idl/{}/{}/{}.idl".format(base, pkg, subdir, stem))
        idl_files.append(idl_file)
        idl_entries.append("{}:{}".format(pkg, idl_file.path))

        # Headers
        for rel in [
            "{}/gen_c/{}/{}/{}.h".format(base, pkg, subdir, snake),
            "{}/gen_c/{}/{}/detail/{}__struct.h".format(base, pkg, subdir, snake),
            "{}/gen_c/{}/{}/detail/{}__functions.h".format(base, pkg, subdir, snake),
            "{}/gen_c/{}/{}/detail/{}__type_support.h".format(base, pkg, subdir, snake),
            "{}/gen_cpp/{}/{}/{}.hpp".format(base, pkg, subdir, snake),
            "{}/gen_cpp/{}/{}/detail/{}__struct.hpp".format(base, pkg, subdir, snake),
            "{}/gen_cpp/{}/{}/detail/{}__builder.hpp".format(base, pkg, subdir, snake),
            "{}/gen_cpp/{}/{}/detail/{}__traits.hpp".format(base, pkg, subdir, snake),
            "{}/gen_cpp/{}/{}/detail/{}__type_support.hpp".format(base, pkg, subdir, snake),
            "{}/ts_fastrtps_c/{}/{}/detail/{}__rosidl_typesupport_fastrtps_c.h".format(base, pkg, subdir, snake),
            "{}/ts_fastrtps_cpp/{}/{}/detail/{}__rosidl_typesupport_fastrtps_cpp.hpp".format(base, pkg, subdir, snake),
            "{}/ts_introspection_c/{}/{}/detail/{}__rosidl_typesupport_introspection_c.h".format(base, pkg, subdir, snake),
            "{}/ts_introspection_cpp/{}/{}/detail/{}__rosidl_typesupport_introspection_cpp.hpp".format(base, pkg, subdir, snake),
        ]:
            hdrs.append(ctx.actions.declare_file(rel))

        # Sources
        for rel in [
            "{}/gen_c/{}/{}/detail/{}__functions.c".format(base, pkg, subdir, snake),
            "{}/ts_fastrtps_c/{}/{}/detail/{}__type_support_c.cpp".format(base, pkg, subdir, snake),
            "{}/ts_fastrtps_cpp/{}/{}/detail/dds_fastrtps/{}__type_support.cpp".format(base, pkg, subdir, snake),
            "{}/ts_introspection_c/{}/{}/detail/{}__type_support.c".format(base, pkg, subdir, snake),
            "{}/ts_introspection_cpp/{}/{}/detail/{}__type_support.cpp".format(base, pkg, subdir, snake),
            "{}/ts_c/{}/{}/{}__type_support.cpp".format(base, pkg, subdir, snake),
            "{}/ts_cpp/{}/{}/{}__type_support.cpp".format(base, pkg, subdir, snake),
        ]:
            srcs.append(ctx.actions.declare_file(rel))

    dep_idl_files = []
    dep_idl_entries = []
    for dep in ctx.attr.idl_deps:
        if Ros2IdlInfo in dep:
            info = dep[Ros2IdlInfo]
            dep_idl_files.append(info.idl_files)
            dep_idl_entries.append(info.idl_entries)

    transitive_dep_files = depset(transitive = dep_idl_files)
    transitive_dep_entries = depset(transitive = dep_idl_entries)

    all_outputs = hdrs + srcs + idl_files

    args = ctx.actions.args()
    args.add(ctx.file._driver.path)
    args.add("--package-name", pkg)
    args.add("--ros2-install-dir", ROS2_INSTALL_DIR)
    args.add("--output-dir", out_dir)
    for f in ctx.files.srcs:
        args.add("--interface-file", f.path)
    for dep in ctx.attr.ros2_deps:
        args.add("--ros2-dep", dep)
    for entry in transitive_dep_entries.to_list():
        args.add("--dep-idl", entry)

    sep = ";" if ROS2_OS == "windows" else ":"
    env = {}
    if ROS2_PYTHONPATH:
        if ROS2_OS == "windows":
            env["PYTHONPATH"] = sep.join([p.replace("/", "\\") for p in ROS2_PYTHONPATH])
        else:
            env["PYTHONPATH"] = sep.join(ROS2_PYTHONPATH)

    if not ROS2_PYTHON:
        fail("Python interpreter for rosidl was not found in ROS2_INSTALL_DIR.")

    ctx.actions.run(
        executable = ROS2_PYTHON,
        arguments = [args],
        inputs = depset(ctx.files.srcs + [ctx.file._driver], transitive = [transitive_dep_files]),
        outputs = all_outputs,
        env = env,
        mnemonic = "Ros2IdlGen",
        progress_message = "Generating ROS 2 C/C++ interfaces for {}".format(pkg),
    )

    return [
        DefaultInfo(files = depset(all_outputs)),
        OutputGroupInfo(
            hdrs = depset(hdrs),
            srcs = depset(srcs),
        ),
        Ros2IdlInfo(
            package_name = pkg,
            idl_files = depset(idl_files, transitive = dep_idl_files),
            idl_entries = depset(idl_entries, transitive = dep_idl_entries),
        ),
    ]

ros2_idl_generate = rule(
    implementation = _ros2_idl_generate_impl,
    attrs = {
        "srcs": attr.label_list(
            allow_files = [".msg", ".srv", ".action"],
            mandatory = True,
        ),
        "package_name": attr.string(default = ""),
        "ros2_deps": attr.string_list(default = []),
        "idl_deps": attr.label_list(
            providers = [Ros2IdlInfo],
            default = [],
        ),
        "_driver": attr.label(
            default = Label("//ros2/private:rosidl_gen.py"),
            allow_single_file = True,
        ),
    },
)
