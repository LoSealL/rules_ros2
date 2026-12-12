# LoSealL/rules_ros2

Lightweight, cross-OS **Bazel 8+ (Bzlmod)** rules for building and running **ROS 2** C++, Python, custom IDL interfaces, and `ros2 launch` targets without `colcon`.

## Why `LoSealL/rules_ros2`

`LoSealL/rules_ros2` follows a **prebuilt ROS 2 underlay + Bazel overlay** architecture: it reuses an existing precompiled ROS 2 installation (`pixi` / RoboStack, `apt`, official Windows zip, or a prebuilt install prefix) and uses Bazel exclusively for your own application code and custom interfaces.

- **Native Windows (MSVC), Linux, and macOS**: First-class Windows MSVC support (`.lib`/`.dll` `cc_import` pairing, `pixi` / `opt/*/bin` runtime DLL discovery, MSVC auto-link suppression, `.cmd` launchers) alongside POSIX `.sh` / `.so` / `.dylib` support.
- **Seconds-level cold builds**: Compiles only your workspace targets and custom `.msg`/`.srv`/`.action` definitions — no recompiling the ROS 2 stack from source.
- **Distro- and package-agnostic**: Works across ROS 2 distributions (Humble, Iron, Jazzy, etc.) and automatically exposes any package installed in your prefix (including Nav2, MoveIt, RViz, and third-party vendor SDKs).
- **Minimal footprint**: Pure Starlark auto-discovery with only two external dependencies (`platforms` and `rules_cc`).
- **Reproducible with `pixi` or Docker**: Pair `LoSealL/rules_ros2` with a committed `pixi.lock` (or a container image) to lock the prebuilt ROS 2 binary base across machines and CI while keeping Bazel builds fast and incremental.

## Key Capabilities

1. **Automatic Dependency Graph Reconstruction (`@ros2`)** — Scans `share/ament_index/resource_index/packages/`, `include/`, `lib/` (`Lib/`), `bin/`, and CMake export metadata (`ament_cmake_export_dependencies-extras.cmake`, `ament_cmake_export_libraries-extras.cmake`, `*Export*.cmake`) to synthesize `cc_import` + `cc_library` targets with transitive dependencies. Declaring `ros2_deps = ["rclcpp"]` automatically pulls in `rcl`, `rcutils`, `rmw`, `ament_index_cpp`, and vendor libraries (e.g. `libyaml_vendor` -> `yaml`).
2. **Bazel-Native Custom IDL Compilation (`.msg`, `.srv`, `.action`)** — Invokes installed `rosidl` generators inside a Bazel action, expands transitive ROS 2 and cross-target Bazel `idl_deps`, and compiles C/C++ typesupport with **static multi-RMW dispatch** (FastRTPS + Introspection) without `dlopen`. The same binary can switch between `rmw_fastrtps_cpp` and `rmw_cyclonedds_cpp` at runtime via `RMW_IMPLEMENTATION`.
3. **Automatic Runtime Environment & `ament_index` Overlays** — Wires `PATH` / `LD_LIBRARY_PATH` / `DYLD_LIBRARY_PATH`, `PYTHONPATH`, and `AMENT_PREFIX_PATH` for C++ nodes, tests, `rclpy` executables, and `ros2 launch` targets, staging Bazel-built nodes, configs, and launch files into an `ament_index` overlay.

## Prerequisites

- **Bazel 8.0+** (tested with Bazel `8.8.0` via `bazelisk`)
- A local prebuilt **ROS 2** installation:
  - **Windows**: `pixi` (RoboStack) or official ROS 2 Windows zip + MSVC (`cl.exe`)
  - **Linux**: `apt` (`/opt/ros/<distro>`), `pixi`, or prebuilt install prefix + GCC/Clang
  - **macOS**: `pixi` / RoboStack + Clang

## Quick Start

### 1. Point Bazel to your ROS 2 installation

Either set `ROS2_INSTALL_DIR` (recommended for `pixi` or custom paths):

```bash
# Windows (Git Bash / PowerShell: $env:ROS2_INSTALL_DIR="C:\pixi_ws")
export ROS2_INSTALL_DIR="C:/pixi_ws"

# Linux
export ROS2_INSTALL_DIR="/opt/ros/humble"
```

Or source your ROS 2 setup script so `AMENT_PREFIX_PATH` is set (`.bazelrc` forwards `ROS2_INSTALL_DIR`, `AMENT_PREFIX_PATH`, `PYTHONPATH`, `LD_LIBRARY_PATH`, and `DYLD_LIBRARY_PATH` via `--repo_env`).

### 2. Run the included examples

```bash
# Run all C++, Python (rclpy), and custom IDL (.msg/.srv/.action + cross-target) tests
bazel test //...

# Switch RMW middleware at runtime on the same build
RMW_IMPLEMENTATION=rmw_cyclonedds_cpp bazel test //... --nocache_test_results

# Run individual C++ / Python nodes or ros2 launch with staged ament_index overlay
bazel run //examples/cpp_node:talker_node
bazel run //examples/py_node:py_talker
bazel run //examples/cpp_node:talker_launch
```

### 3. Consume `LoSealL/rules_ros2` in another Bzlmod workspace

In your `MODULE.bazel`:

```starlark
bazel_dep(name = "rules_ros2", version = "0.1.0")
git_override(
    module_name = "rules_ros2",
    remote = "https://github.com/LoSealL/rules_ros2.git",
    commit = "<commit-sha>",
)

# Optional: pin an explicit ROS 2 installation directory instead of relying on env vars
ros2 = use_extension("@rules_ros2//ros2:extensions.bzl", "ros2")
ros2.configure(install_dir = "/opt/ros/humble")
use_repo(ros2, "ros2")
```

## Rules Reference (`@rules_ros2//ros2:defs.bzl`)

| Rule / Macro | Purpose |
| :--- | :--- |
| `ros2_cc_library` | C++ library with `ros2_deps = ["rclcpp", "std_msgs", ...]` and cross-OS compiler flags (`/DNOMINMAX`, `/D_USE_MATH_DEFINES` on Windows). Supports `select()` in `deps` and `copts`. |
| `ros2_cc_binary` | Runnable ROS 2 C++ node with automatic runtime environment (`PATH`/`LD_LIBRARY_PATH`/`AMENT_PREFIX_PATH`). |
| `ros2_cc_test` | ROS 2 C++ test with automatic runtime environment and inherited ROS env vars (`ROS_DOMAIN_ID`, `RMW_IMPLEMENTATION`, `ROS_LOCALHOST_ONLY`, `ROS_AUTOMATIC_DISCOVERY_RANGE`, `FASTRTPS_DEFAULT_PROFILES_FILE`, `CYCLONEDDS_URI`). |
| `ros2_interface_library` | Generates and compiles C/C++ bindings + static FastRTPS/Introspection typesupport from `.msg`, `.srv`, and `.action` files. Supports `ros2_deps` (installed ROS 2 interfaces) and `idl_deps` (other Bazel `ros2_interface_library` targets). |
| `ros2_py_library` | Python library for `rclpy` modules with transitive runfiles propagation. |
| `ros2_py_binary` / `ros2_py_test` | Runnable / testable `rclpy` entry points with cross-OS `.cmd` / `.sh` launchers that preserve incoming `AMENT_PREFIX_PATH` overlays and resolve Bazel runfiles. |
| `ros2_package` | Stages Bazel-built nodes, libraries, launch files, config files, and optional `package.xml` into an `ament_index` overlay (`lib/<pkg>/`, `share/<pkg>/`, `share/ament_index/resource_index/packages/<pkg>`). |
| `ros2_launch` | Runs a ROS 2 launch file (`.py`, `.xml`, `.yaml`) against one or more `ros2_package` overlays. |
| `ros2_dep(pkg)` | Helper returning the `@ros2//:<pkg>` label for direct use inside native rules. |

### Example `BUILD.bazel`

```starlark
load(
    "@rules_ros2//ros2:defs.bzl",
    "ros2_cc_binary",
    "ros2_cc_test",
    "ros2_interface_library",
    "ros2_launch",
    "ros2_package",
)

ros2_interface_library(
    name = "my_msgs",
    srcs = [
        "msg/RobotStatus.msg",
        "srv/SetSpeed.srv",
        "action/MoveBase.action",
    ],
    ros2_deps = ["std_msgs"],
)

ros2_cc_binary(
    name = "controller_node",
    srcs = ["controller_node.cpp"],
    deps = [":my_msgs"],
    ros2_deps = ["rclcpp", "rclcpp_action", "geometry_msgs"],
)

ros2_package(
    name = "my_robot_pkg",
    nodes = [":controller_node"],
    launch_files = ["launch/robot.launch.py"],
)

ros2_launch(
    name = "robot_launch",
    launch_file = "launch/robot.launch.py",
    packages = [":my_robot_pkg"],
)
```

## Current Scope & Roadmap (v0.1.0)

- **Verified**: End-to-end builds, FastRTPS & CycloneDDS tests, custom `.msg`/`.srv`/`.action` (including `rclcpp_action` and cross-target `idl_deps`), `rclpy`, and `ros2_launch` verified on Windows (MSVC + `pixi`).
- **Planned next**:
  - CI verification matrix across Ubuntu (Humble & Jazzy), Windows (MSVC + `pixi`), and macOS.
  - Python interface bindings (`rosidl_generator_py`) and `ament_index` registration for `ros2_interface_library`.
  - `pluginlib` / `rclcpp_components` registration rules.
  - Toolchain-based ROS 2 configuration for multi-installation workspaces.

## Similar Projects

- [`mvukov/rules_ros2`](https://github.com/mvukov/rules_ros2) — Builds the entire ROS 2 stack hermetically from source on Ubuntu Linux (CycloneDDS), whereas `LoSealL/rules_ros2` reuses prebuilt local ROS 2 installations across Windows (MSVC), Linux, and macOS.
- [`openrobotics/ros-central-registry`](https://github.com/openrobotics/ros-central-registry) — Official Open Robotics Bazel 9 module registry that compiles ROS 2 Lyrical packages from source with a hermetic LLVM toolchain, whereas `LoSealL/rules_ros2` is distro-agnostic and wraps preinstalled binaries on Bazel 8+.
- [`RobotLocomotion/drake-ros` (`bazel_ros2_rules`)](https://github.com/RobotLocomotion/drake-ros/tree/main/bazel_ros2_rules) — Also wraps a preinstalled local ROS 2 distribution, but targets Ubuntu Linux + Jazzy using Python metadata scrapers rather than pure-Starlark cross-OS discovery with Windows MSVC support.
