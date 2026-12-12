"""Public Bazel rules and macros for building ROS 2 C++ and Python packages without colcon."""

load("@ros2//:config.bzl", "ROS2_INSTALL_DIR", "ROS2_OS", "ROS2_RUNTIME_DIRS")
load("@rules_cc//cc:defs.bzl", "cc_binary", "cc_library", "cc_test")
load("//ros2/private:idl.bzl", "ros2_idl_generate")
load(
    "//ros2/private:py.bzl",
    _ros2_launch = "ros2_launch",
    _ros2_package = "ros2_package",
    _ros2_py_binary = "ros2_py_binary",
    _ros2_py_library = "ros2_py_library",
    _ros2_py_test = "ros2_py_test",
)

_WINDOWS_CONSTRAINT = Label("@platforms//os:windows")

ros2_launch = _ros2_launch
ros2_package = _ros2_package
ros2_py_library = _ros2_py_library
ros2_py_binary = _ros2_py_binary
ros2_py_test = _ros2_py_test

def ros2_dep(pkg, repo = "@ros2"):
    """Return the Bazel Label for an auto-discovered ROS 2 package."""
    if pkg.startswith("@") or pkg.startswith("//") or pkg.startswith(":"):
        return pkg
    if repo == "@ros2":
        return Label("@ros2//:{}".format(pkg))
    return "{}//:{}".format(repo, pkg)

def _resolve_ros2_deps(ros2_deps, repo = "@ros2"):
    resolved = []
    for pkg in ros2_deps:
        label = ros2_dep(pkg, repo = repo)
        if label not in resolved:
            resolved.append(label)
    return resolved

def _combine_deps(deps, ros2_deps, extra_deps = [], repo = "@ros2"):
    """Combine static deps, ros2_deps, and potentially select()-wrapped deps without list()."""
    base = list(extra_deps) + _resolve_ros2_deps(ros2_deps, repo = repo)
    if deps:
        return base + deps
    return base

def _default_copts():
    return select({
        _WINDOWS_CONSTRAINT: [
            "/DNOMINMAX",
            "/D_USE_MATH_DEFINES",
        ],
        "//conditions:default": [],
    })

def _combine_copts(copts):
    if copts:
        return _default_copts() + copts
    return _default_copts()

def _runtime_env(extra_env = None):
    env = {
        "AMENT_PREFIX_PATH": ROS2_INSTALL_DIR,
    }
    if ROS2_OS == "windows":
        install_win = ROS2_INSTALL_DIR.replace("/", "\\")
        env["AMENT_PREFIX_PATH"] = install_win
        win_dirs = [d.replace("/", "\\") for d in ROS2_RUNTIME_DIRS]
        win_dirs.extend(["C:\\Windows\\System32", "C:\\Windows"])
        env["PATH"] = ";".join(win_dirs)
    elif ROS2_OS == "macos":
        if ROS2_RUNTIME_DIRS:
            env["DYLD_LIBRARY_PATH"] = ":".join(ROS2_RUNTIME_DIRS)
    else:
        if ROS2_RUNTIME_DIRS:
            env["LD_LIBRARY_PATH"] = ":".join(ROS2_RUNTIME_DIRS)

    if extra_env:
        env.update(extra_env)
    return env

def ros2_cc_library(
        name,
        ros2_deps = [],
        deps = [],
        copts = [],
        ros2_repo = "@ros2",
        **kwargs):
    """Build a C++ library that depends on ROS 2 packages. Supports select() in copts and deps."""
    cc_library(
        name = name,
        deps = _combine_deps(deps, ros2_deps, repo = ros2_repo),
        copts = _combine_copts(copts),
        **kwargs
    )

def ros2_cc_binary(
        name,
        ros2_deps = [],
        deps = [],
        copts = [],
        env = None,
        ros2_repo = "@ros2",
        **kwargs):
    """Build a runnable ROS 2 C++ node executable with automatic runtime environment."""
    cc_binary(
        name = name,
        deps = _combine_deps(deps, ros2_deps, repo = ros2_repo),
        copts = _combine_copts(copts),
        env = _runtime_env(env),
        **kwargs
    )

_ROS2_TEST_ENV_INHERIT = [
    "ROS_DOMAIN_ID",
    "RMW_IMPLEMENTATION",
    "ROS_LOCALHOST_ONLY",
    "ROS_AUTOMATIC_DISCOVERY_RANGE",
    "FASTRTPS_DEFAULT_PROFILES_FILE",
    "CYCLONEDDS_URI",
]

def _split_idl_dep(dep):
    lbl = native.package_relative_label(dep)
    base_name = lbl.name[:-4] if lbl.name.endswith("_idl") else lbl.name
    return lbl.same_package_label(base_name), lbl.same_package_label(base_name + "_idl")

def ros2_cc_test(
        name,
        ros2_deps = [],
        deps = [],
        copts = [],
        env = None,
        env_inherit = None,
        ros2_repo = "@ros2",
        **kwargs):
    """Build and run a ROS 2 C++ test with automatic runtime environment."""
    inherited = list(env_inherit) if env_inherit else []
    for var in _ROS2_TEST_ENV_INHERIT:
        if var not in inherited:
            inherited.append(var)

    cc_test(
        name = name,
        deps = _combine_deps(deps, ros2_deps, repo = ros2_repo),
        copts = _combine_copts(copts),
        env = _runtime_env(env),
        env_inherit = inherited,
        **kwargs
    )

def ros2_interface_library(
        name,
        srcs,
        package_name = "",
        ros2_deps = [],
        idl_deps = [],
        deps = [],
        ros2_repo = "@ros2",
        tags = None,
        testonly = None,
        visibility = None):
    """Generate and compile ROS 2 C/C++ message/service/action interfaces (.msg/.srv/.action)."""
    pkg = package_name or name
    gen_name = name + "_idl"
    hdrs_name = name + "_idl_hdrs"
    srcs_name = name + "_idl_srcs"
    gen_base = gen_name + "_gen"

    resolved_idl_deps = []
    cc_idl_deps = []
    for d in idl_deps:
        cc_lbl, idl_lbl = _split_idl_dep(d)
        if cc_lbl not in cc_idl_deps:
            cc_idl_deps.append(cc_lbl)
        if idl_lbl not in resolved_idl_deps:
            resolved_idl_deps.append(idl_lbl)

    common_kwargs = {}
    if tags != None:
        common_kwargs["tags"] = tags
    if testonly != None:
        common_kwargs["testonly"] = testonly

    ros2_idl_generate(
        name = gen_name,
        srcs = srcs,
        package_name = pkg,
        ros2_deps = ros2_deps,
        idl_deps = resolved_idl_deps,
        visibility = visibility,
        **common_kwargs
    )

    native.filegroup(
        name = hdrs_name,
        srcs = [":" + gen_name],
        output_group = "hdrs",
        visibility = ["//visibility:private"],
        **common_kwargs
    )

    native.filegroup(
        name = srcs_name,
        srcs = [":" + gen_name],
        output_group = "srcs",
        visibility = ["//visibility:private"],
        **common_kwargs
    )

    base_ros2_deps = [
        "rosidl_runtime_c",
        "rosidl_runtime_cpp",
        "rosidl_typesupport_c",
        "rosidl_typesupport_cpp",
        "rosidl_typesupport_fastrtps_c",
        "rosidl_typesupport_fastrtps_cpp",
        "rosidl_typesupport_introspection_c",
        "rosidl_typesupport_introspection_cpp",
        "action_msgs",
        "unique_identifier_msgs",
        "fastcdr",
    ]
    all_ros2_deps = list(base_ros2_deps)
    for d in ros2_deps:
        if d not in all_ros2_deps:
            all_ros2_deps.append(d)

    cc_library(
        name = name,
        srcs = [":" + srcs_name],
        hdrs = [":" + hdrs_name],
        includes = [
            gen_base + "/gen_c",
            gen_base + "/gen_cpp",
            gen_base + "/ts_fastrtps_c",
            gen_base + "/ts_fastrtps_cpp",
            gen_base + "/ts_introspection_c",
            gen_base + "/ts_introspection_cpp",
        ],
        local_defines = [
            "ROSIDL_TYPESUPPORT_CPP_BUILDING_DLL",
            "ROSIDL_TYPESUPPORT_INTROSPECTION_CPP_BUILDING_DLL",
        ],
        defines = [
            "ROSIDL_GENERATOR_C_BUILDING_DLL_" + pkg,
            "ROSIDL_GENERATOR_CPP_BUILDING_DLL_" + pkg,
            "ROSIDL_TYPESUPPORT_FASTRTPS_C_BUILDING_DLL_" + pkg,
            "ROSIDL_TYPESUPPORT_FASTRTPS_CPP_BUILDING_DLL_" + pkg,
            "ROSIDL_TYPESUPPORT_INTROSPECTION_C_BUILDING_DLL_" + pkg,
        ],
        copts = _default_copts(),
        deps = _combine_deps(deps, all_ros2_deps, extra_deps = cc_idl_deps, repo = ros2_repo),
        visibility = visibility,
        **common_kwargs
    )
