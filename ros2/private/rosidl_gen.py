"""Cross-OS ROS 2 rosidl C/C++ code generation driver for rules_ros2."""

import argparse
import json
from pathlib import Path
import shutil
import sys
import tempfile


def _expand_ros2_deps(ros2_install_dir: Path, initial_pkgs: list[str]) -> list[str]:
    """Expand ROS 2 package dependencies transitively via ament_cmake metadata."""
    share_dir = ros2_install_dir / "share"
    visited: list[str] = []
    seen: set[str] = set()
    queue: list[str] = list(initial_pkgs)
    marker = 'set(_exported_dependencies "'
    while queue:
        pkg = queue.pop(0)
        if not pkg or pkg in seen:
            continue
        seen.add(pkg)
        visited.append(pkg)
        deps_cmake = share_dir / pkg / "cmake" / "ament_cmake_export_dependencies-extras.cmake"
        if deps_cmake.is_file():
            content = deps_cmake.read_text(encoding="utf-8", errors="ignore")
            idx = content.find(marker)
            if idx != -1:
                start = idx + len(marker)
                end = content.find('"', start)
                if end != -1:
                    for item in content[start:end].split(";"):
                        item = item.strip()
                        if item and item not in seen:
                            queue.append(item)
    return visited


def _discover_dep_idl_tuples(ros2_install_dir: Path, dep_pkgs: list[str]) -> list[str]:
    """Find all .idl files for installed ROS 2 dependency packages."""
    tuples = []
    seen = set()
    share_dir = ros2_install_dir / "share"
    for pkg in dep_pkgs:
        pkg_share = share_dir / pkg
        if not pkg_share.is_dir():
            continue
        for idl_file in sorted(pkg_share.rglob("*.idl")):
            entry = f"{pkg}:{idl_file.as_posix()}"
            if entry not in seen:
                seen.add(entry)
                tuples.append(entry)
    return tuples


def _convert_interfaces_to_idl(
    package_name: str,
    interface_files: list[str],
    stage_root: Path,
    idl_out_root: Path,
) -> list[str]:
    """Convert .msg / .srv / .action files to .idl using rosidl_adapter."""
    from rosidl_adapter.action import convert_action_to_idl
    from rosidl_adapter.msg import convert_msg_to_idl
    from rosidl_adapter.srv import convert_srv_to_idl

    idl_tuples = []
    for raw_path in interface_files:
        src = Path(raw_path).resolve()
        ext = src.suffix.lower()
        if ext == ".msg":
            subdir = "msg"
        elif ext == ".srv":
            subdir = "srv"
        elif ext == ".action":
            subdir = "action"
        else:
            raise ValueError(f"Unsupported ROS 2 interface file: {raw_path}")

        staged_dir = stage_root / subdir
        staged_dir.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, staged_dir / src.name)

        idl_subdir = idl_out_root / subdir
        idl_subdir.mkdir(parents=True, exist_ok=True)

        rel_input = Path(subdir) / src.name
        if ext == ".msg":
            convert_msg_to_idl(stage_root, package_name, rel_input, idl_subdir)
        elif ext == ".srv":
            convert_srv_to_idl(stage_root, package_name, rel_input, idl_subdir)
        elif ext == ".action":
            convert_action_to_idl(stage_root, package_name, rel_input, idl_subdir)

        idl_rel = (Path(subdir) / (src.stem + ".idl")).as_posix()
        idl_tuples.append(f"{idl_out_root.as_posix()}:{idl_rel}")

    return idl_tuples


def _write_args_json(
    path: Path,
    package_name: str,
    idl_tuples: list[str],
    dep_tuples: list[str],
    output_dir: Path,
    template_dir: Path,
) -> str:
    data = {
        "package_name": package_name,
        "idl_tuples": idl_tuples,
        "ros_interface_dependencies": dep_tuples,
        "output_dir": output_dir.as_posix(),
        "template_dir": template_dir.as_posix(),
        "target_dependencies": [],
    }
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2), encoding="utf-8")
    return path.as_posix()


def _interface_members(ext: str, stem: str) -> tuple[str, list[str], list[str], str | None]:
    if ext == ".msg":
        return "msg", [stem], [], None
    if ext == ".srv":
        return "srv", [f"{stem}_Request", f"{stem}_Response"], [stem], None
    if ext == ".action":
        return (
            "action",
            [
                f"{stem}_Goal",
                f"{stem}_Result",
                f"{stem}_Feedback",
                f"{stem}_SendGoal_Request",
                f"{stem}_SendGoal_Response",
                f"{stem}_GetResult_Request",
                f"{stem}_GetResult_Response",
                f"{stem}_FeedbackMessage",
            ],
            [f"{stem}_SendGoal", f"{stem}_GetResult"],
            stem,
        )
    raise ValueError(f"Unsupported ROS 2 interface extension: {ext}")


def _generate_static_ts_c(pkg: str, interface_files: list[str], out_dir: Path) -> None:
    """Generate static multi-typesupport C dispatchers (fastrtps + introspection) without dlopen."""
    from rosidl_cmake import convert_camel_case_to_lower_case_underscore

    for raw_path in interface_files:
        src = Path(raw_path)
        ext = src.suffix.lower()
        stem = src.stem
        snake = convert_camel_case_to_lower_case_underscore(stem)
        subdir, msg_types, srv_types, action_stem = _interface_members(ext, stem)

        dst = out_dir / subdir / f"{snake}__type_support.cpp"
        dst.parent.mkdir(parents=True, exist_ok=True)

        lines = [
            "#include <cstring>",
            '#include "rosidl_runtime_c/message_type_support_struct.h"',
        ]
        if srv_types:
            lines.append('#include "rosidl_runtime_c/service_type_support_struct.h"')
        if action_stem:
            lines.extend([
                '#include "rosidl_runtime_c/action_type_support_struct.h"',
                '#include "action_msgs/msg/goal_status_array.h"',
                '#include "action_msgs/srv/cancel_goal.h"',
                f'#include "{pkg}/action/{snake}.h"',
            ])
        lines.extend([
            '#include "rosidl_typesupport_c/identifier.h"',
            '#include "rosidl_typesupport_fastrtps_c/identifier.h"',
            '#include "rosidl_typesupport_introspection_c/identifier.h"',
            f'#include "{pkg}/{subdir}/detail/{snake}__struct.h"',
            f'#include "{pkg}/{subdir}/detail/{snake}__type_support.h"',
            f'#include "{pkg}/{subdir}/detail/{snake}__rosidl_typesupport_fastrtps_c.h"',
            f'#include "{pkg}/{subdir}/detail/{snake}__rosidl_typesupport_introspection_c.h"',
            "",
            "namespace {",
        ])

        for mt in msg_types:
            lines.append(
                f"""const rosidl_message_type_support_t * get_static_msg_{mt}(
    const rosidl_message_type_support_t *, const char * identifier) {{
  if (identifier == nullptr) {{
    return nullptr;
  }}
  if (std::strcmp(identifier, rosidl_typesupport_fastrtps_c__identifier) == 0) {{
    return ROSIDL_TYPESUPPORT_INTERFACE__MESSAGE_SYMBOL_NAME(
        rosidl_typesupport_fastrtps_c, {pkg}, {subdir}, {mt})();
  }}
  if (std::strcmp(identifier, rosidl_typesupport_introspection_c__identifier) == 0) {{
    return ROSIDL_TYPESUPPORT_INTERFACE__MESSAGE_SYMBOL_NAME(
        rosidl_typesupport_introspection_c, {pkg}, {subdir}, {mt})();
  }}
  return nullptr;
}}"""
            )

        for st in srv_types:
            lines.append(
                f"""const rosidl_service_type_support_t * get_static_srv_{st}(
    const rosidl_service_type_support_t *, const char * identifier) {{
  if (identifier == nullptr) {{
    return nullptr;
  }}
  if (std::strcmp(identifier, rosidl_typesupport_fastrtps_c__identifier) == 0) {{
    return ROSIDL_TYPESUPPORT_INTERFACE__SERVICE_SYMBOL_NAME(
        rosidl_typesupport_fastrtps_c, {pkg}, {subdir}, {st})();
  }}
  if (std::strcmp(identifier, rosidl_typesupport_introspection_c__identifier) == 0) {{
    return ROSIDL_TYPESUPPORT_INTERFACE__SERVICE_SYMBOL_NAME(
        rosidl_typesupport_introspection_c, {pkg}, {subdir}, {st})();
  }}
  return nullptr;
}}"""
            )

        lines.append("}  // namespace")
        lines.append("")
        lines.append('extern "C" {')

        for mt in msg_types:
            lines.append(
                f"""const rosidl_message_type_support_t *
ROSIDL_TYPESUPPORT_INTERFACE__MESSAGE_SYMBOL_NAME(
    rosidl_typesupport_c, {pkg}, {subdir}, {mt})() {{
  static const rosidl_message_type_support_t handle = {{
    rosidl_typesupport_c__typesupport_identifier,
    nullptr,
    &get_static_msg_{mt},
  }};
  return &handle;
}}"""
            )

        for st in srv_types:
            lines.append(
                f"""const rosidl_service_type_support_t *
ROSIDL_TYPESUPPORT_INTERFACE__SERVICE_SYMBOL_NAME(
    rosidl_typesupport_c, {pkg}, {subdir}, {st})() {{
  static const rosidl_service_type_support_t handle = {{
    rosidl_typesupport_c__typesupport_identifier,
    nullptr,
    &get_static_srv_{st},
  }};
  return &handle;
}}"""
            )

        if action_stem:
            lines.append(
                f"""const rosidl_action_type_support_t *
ROSIDL_TYPESUPPORT_INTERFACE__ACTION_SYMBOL_NAME(
    rosidl_typesupport_c, {pkg}, action, {action_stem})() {{
  static const rosidl_action_type_support_t handle = {{
    ROSIDL_TYPESUPPORT_INTERFACE__SERVICE_SYMBOL_NAME(
        rosidl_typesupport_c, {pkg}, action, {action_stem}_SendGoal)(),
    ROSIDL_TYPESUPPORT_INTERFACE__SERVICE_SYMBOL_NAME(
        rosidl_typesupport_c, {pkg}, action, {action_stem}_GetResult)(),
    ROSIDL_TYPESUPPORT_INTERFACE__SERVICE_SYMBOL_NAME(
        rosidl_typesupport_c, action_msgs, srv, CancelGoal)(),
    ROSIDL_TYPESUPPORT_INTERFACE__MESSAGE_SYMBOL_NAME(
        rosidl_typesupport_c, {pkg}, action, {action_stem}_FeedbackMessage)(),
    ROSIDL_TYPESUPPORT_INTERFACE__MESSAGE_SYMBOL_NAME(
        rosidl_typesupport_c, action_msgs, msg, GoalStatusArray)(),
  }};
  return &handle;
}}"""
            )

        lines.append('}  // extern "C"')
        dst.write_text("\n".join(lines) + "\n", encoding="utf-8")


def _generate_static_ts_cpp(pkg: str, interface_files: list[str], out_dir: Path) -> None:
    """Generate static multi-typesupport C++ dispatchers (fastrtps + introspection) without dlopen."""
    from rosidl_cmake import convert_camel_case_to_lower_case_underscore

    for raw_path in interface_files:
        src = Path(raw_path)
        ext = src.suffix.lower()
        stem = src.stem
        snake = convert_camel_case_to_lower_case_underscore(stem)
        subdir, msg_types, srv_types, action_stem = _interface_members(ext, stem)

        dst = out_dir / subdir / f"{snake}__type_support.cpp"
        dst.parent.mkdir(parents=True, exist_ok=True)

        lines = [
            "#include <cstring>",
            '#include "rosidl_runtime_c/message_type_support_struct.h"',
        ]
        if srv_types:
            lines.append('#include "rosidl_runtime_c/service_type_support_struct.h"')
        if action_stem:
            lines.extend([
                '#include "rosidl_runtime_c/action_type_support_struct.h"',
                '#include "action_msgs/msg/goal_status_array.hpp"',
                '#include "action_msgs/srv/cancel_goal.hpp"',
                '#include "rosidl_typesupport_cpp/action_type_support.hpp"',
            ])
        lines.extend([
            '#include "rosidl_typesupport_cpp/identifier.hpp"',
            '#include "rosidl_typesupport_cpp/message_type_support.hpp"',
        ])
        if srv_types:
            lines.append('#include "rosidl_typesupport_cpp/service_type_support.hpp"')
        lines.extend([
            '#include "rosidl_typesupport_cpp/visibility_control.h"',
            '#include "rosidl_typesupport_fastrtps_cpp/identifier.hpp"',
            '#include "rosidl_typesupport_introspection_cpp/identifier.hpp"',
            f'#include "{pkg}/{subdir}/detail/{snake}__struct.hpp"',
            f'#include "{pkg}/{subdir}/detail/{snake}__rosidl_typesupport_fastrtps_cpp.hpp"',
            f'#include "{pkg}/{subdir}/detail/{snake}__rosidl_typesupport_introspection_cpp.hpp"',
            "",
            "namespace {",
        ])

        for mt in msg_types:
            lines.append(
                f"""const rosidl_message_type_support_t * get_static_msg_{mt}(
    const rosidl_message_type_support_t *, const char * identifier) {{
  if (identifier == nullptr) {{
    return nullptr;
  }}
  if (std::strcmp(identifier, rosidl_typesupport_fastrtps_cpp::typesupport_identifier) == 0) {{
    return ROSIDL_TYPESUPPORT_INTERFACE__MESSAGE_SYMBOL_NAME(
        rosidl_typesupport_fastrtps_cpp, {pkg}, {subdir}, {mt})();
  }}
  if (std::strcmp(identifier, rosidl_typesupport_introspection_cpp::typesupport_identifier) == 0) {{
    return ROSIDL_TYPESUPPORT_INTERFACE__MESSAGE_SYMBOL_NAME(
        rosidl_typesupport_introspection_cpp, {pkg}, {subdir}, {mt})();
  }}
  return nullptr;
}}"""
            )

        for st in srv_types:
            lines.append(
                f"""const rosidl_service_type_support_t * get_static_srv_{st}(
    const rosidl_service_type_support_t *, const char * identifier) {{
  if (identifier == nullptr) {{
    return nullptr;
  }}
  if (std::strcmp(identifier, rosidl_typesupport_fastrtps_cpp::typesupport_identifier) == 0) {{
    return ROSIDL_TYPESUPPORT_INTERFACE__SERVICE_SYMBOL_NAME(
        rosidl_typesupport_fastrtps_cpp, {pkg}, {subdir}, {st})();
  }}
  if (std::strcmp(identifier, rosidl_typesupport_introspection_cpp::typesupport_identifier) == 0) {{
    return ROSIDL_TYPESUPPORT_INTERFACE__SERVICE_SYMBOL_NAME(
        rosidl_typesupport_introspection_cpp, {pkg}, {subdir}, {st})();
  }}
  return nullptr;
}}"""
            )

        lines.append("}  // namespace")
        lines.append("")
        lines.append("namespace rosidl_typesupport_cpp {")

        for mt in msg_types:
            lines.append(
                f"""template<>
ROSIDL_TYPESUPPORT_CPP_PUBLIC
const rosidl_message_type_support_t *
get_message_type_support_handle<{pkg}::{subdir}::{mt}>() {{
  static const rosidl_message_type_support_t handle = {{
    ::rosidl_typesupport_cpp::typesupport_identifier,
    nullptr,
    &get_static_msg_{mt},
  }};
  return &handle;
}}"""
            )

        for st in srv_types:
            lines.append(
                f"""template<>
ROSIDL_TYPESUPPORT_CPP_PUBLIC
const rosidl_service_type_support_t *
get_service_type_support_handle<{pkg}::{subdir}::{st}>() {{
  static const rosidl_service_type_support_t handle = {{
    ::rosidl_typesupport_cpp::typesupport_identifier,
    nullptr,
    &get_static_srv_{st},
  }};
  return &handle;
}}"""
            )

        if action_stem:
            lines.append(
                f"""template<>
ROSIDL_TYPESUPPORT_CPP_PUBLIC
const rosidl_action_type_support_t *
get_action_type_support_handle<{pkg}::action::{action_stem}>() {{
  static const rosidl_action_type_support_t handle = {{
    get_service_type_support_handle<{pkg}::action::{action_stem}_SendGoal>(),
    get_service_type_support_handle<{pkg}::action::{action_stem}_GetResult>(),
    get_service_type_support_handle<::action_msgs::srv::CancelGoal>(),
    get_message_type_support_handle<{pkg}::action::{action_stem}_FeedbackMessage>(),
    get_message_type_support_handle<::action_msgs::msg::GoalStatusArray>(),
  }};
  return &handle;
}}"""
            )

        lines.append('extern "C" {')

        for mt in msg_types:
            lines.append(
                f"""ROSIDL_TYPESUPPORT_CPP_PUBLIC
const rosidl_message_type_support_t *
ROSIDL_TYPESUPPORT_INTERFACE__MESSAGE_SYMBOL_NAME(
    rosidl_typesupport_cpp, {pkg}, {subdir}, {mt})() {{
  return get_message_type_support_handle<{pkg}::{subdir}::{mt}>();
}}"""
            )

        for st in srv_types:
            lines.append(
                f"""ROSIDL_TYPESUPPORT_CPP_PUBLIC
const rosidl_service_type_support_t *
ROSIDL_TYPESUPPORT_INTERFACE__SERVICE_SYMBOL_NAME(
    rosidl_typesupport_cpp, {pkg}, {subdir}, {st})() {{
  return get_service_type_support_handle<{pkg}::{subdir}::{st}>();
}}"""
            )

        if action_stem:
            lines.append(
                f"""ROSIDL_TYPESUPPORT_CPP_PUBLIC
const rosidl_action_type_support_t *
ROSIDL_TYPESUPPORT_INTERFACE__ACTION_SYMBOL_NAME(
    rosidl_typesupport_cpp, {pkg}, action, {action_stem})() {{
  return get_action_type_support_handle<{pkg}::action::{action_stem}>();
}}"""
            )

        lines.append("}")
        lines.append("}  // namespace rosidl_typesupport_cpp")
        dst.write_text("\n".join(lines) + "\n", encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate ROS 2 C/C++ interface code via rosidl.")
    parser.add_argument("--package-name", required=True)
    parser.add_argument("--ros2-install-dir", required=True)
    parser.add_argument("--output-dir", required=True)
    parser.add_argument("--interface-file", action="append", default=[], dest="interface_files")
    parser.add_argument("--ros2-dep", action="append", default=[], dest="ros2_deps")
    parser.add_argument("--dep-idl", action="append", default=[], dest="dep_idls")
    args = parser.parse_args()

    ros2_install_dir = Path(args.ros2_install_dir).resolve()
    out_root = Path(args.output_dir).resolve()
    pkg = args.package_name
    idl_root = out_root / "_idl" / pkg
    share_dir = ros2_install_dir / "share"

    initial_deps = list(args.ros2_deps)
    for required_dep in ("builtin_interfaces", "action_msgs", "unique_identifier_msgs"):
        if required_dep not in initial_deps:
            initial_deps.append(required_dep)
    dep_pkgs = _expand_ros2_deps(ros2_install_dir, initial_deps)

    def _out(sub: str) -> Path:
        p = out_root / sub / pkg
        p.mkdir(parents=True, exist_ok=True)
        return p

    def _render_visibility_header(gen_pkg: str, sub: str, filename: str) -> None:
        tpl = share_dir / gen_pkg / "resource" / (filename + ".in")
        dst = _out(sub) / "msg" / filename
        dst.parent.mkdir(parents=True, exist_ok=True)
        content = tpl.read_text(encoding="utf-8")
        content = content.replace("@PROJECT_NAME@", pkg)
        content = content.replace("@PROJECT_NAME_UPPER@", pkg.upper())
        dst.write_text(content, encoding="utf-8")

    with tempfile.TemporaryDirectory(prefix="rosidl_gen_") as tmp_dir:
        tmp_path = Path(tmp_dir)
        stage_root = tmp_path / "stage"
        args_root = tmp_path / "args"

        idl_tuples = _convert_interfaces_to_idl(pkg, args.interface_files, stage_root, idl_root)
        dep_tuples = _discover_dep_idl_tuples(ros2_install_dir, dep_pkgs)
        for item in args.dep_idls:
            dep_pkg, dep_path = item.split(":", 1)
            resolved = Path(dep_path).resolve().as_posix()
            entry = f"{dep_pkg}:{resolved}"
            if entry not in dep_tuples:
                dep_tuples.append(entry)

        _render_visibility_header(
            "rosidl_generator_c", "gen_c", "rosidl_generator_c__visibility_control.h"
        )
        _render_visibility_header(
            "rosidl_generator_cpp", "gen_cpp", "rosidl_generator_cpp__visibility_control.hpp"
        )
        _render_visibility_header(
            "rosidl_typesupport_fastrtps_c",
            "ts_fastrtps_c",
            "rosidl_typesupport_fastrtps_c__visibility_control.h",
        )
        _render_visibility_header(
            "rosidl_typesupport_fastrtps_cpp",
            "ts_fastrtps_cpp",
            "rosidl_typesupport_fastrtps_cpp__visibility_control.h",
        )
        _render_visibility_header(
            "rosidl_typesupport_introspection_c",
            "ts_introspection_c",
            "rosidl_typesupport_introspection_c__visibility_control.h",
        )

        # 1. rosidl_generator_c
        from rosidl_generator_c import generate_c
        args_file = _write_args_json(
            args_root / "generator_c.json",
            pkg,
            idl_tuples,
            dep_tuples,
            _out("gen_c"),
            share_dir / "rosidl_generator_c" / "resource",
        )
        generate_c(args_file)

        # 2. rosidl_generator_cpp
        from rosidl_generator_cpp import generate_cpp
        args_file = _write_args_json(
            args_root / "generator_cpp.json",
            pkg,
            idl_tuples,
            dep_tuples,
            _out("gen_cpp"),
            share_dir / "rosidl_generator_cpp" / "resource",
        )
        generate_cpp(args_file)

        # 3. rosidl_typesupport_fastrtps_c & cpp
        from rosidl_typesupport_fastrtps_c import generate_typesupport_fastrtps_c as generate_fastrtps_c
        args_file = _write_args_json(
            args_root / "typesupport_fastrtps_c.json",
            pkg,
            idl_tuples,
            dep_tuples,
            _out("ts_fastrtps_c"),
            share_dir / "rosidl_typesupport_fastrtps_c" / "resource",
        )
        generate_fastrtps_c(args_file)

        from rosidl_typesupport_fastrtps_cpp import generate_cpp as generate_fastrtps_cpp
        args_file = _write_args_json(
            args_root / "typesupport_fastrtps_cpp.json",
            pkg,
            idl_tuples,
            dep_tuples,
            _out("ts_fastrtps_cpp"),
            share_dir / "rosidl_typesupport_fastrtps_cpp" / "resource",
        )
        generate_fastrtps_cpp(args_file)

        # 4. rosidl_typesupport_introspection_c & cpp
        from rosidl_typesupport_introspection_c import generate_c as generate_introspection_c
        args_file = _write_args_json(
            args_root / "typesupport_introspection_c.json",
            pkg,
            idl_tuples,
            dep_tuples,
            _out("ts_introspection_c"),
            share_dir / "rosidl_typesupport_introspection_c" / "resource",
        )
        generate_introspection_c(args_file)

        from rosidl_typesupport_introspection_cpp import generate_cpp as generate_introspection_cpp
        args_file = _write_args_json(
            args_root / "typesupport_introspection_cpp.json",
            pkg,
            idl_tuples,
            dep_tuples,
            _out("ts_introspection_cpp"),
            share_dir / "rosidl_typesupport_introspection_cpp" / "resource",
        )
        generate_introspection_cpp(args_file)

        # 5. Static multi-typesupport dispatchers for C and C++ (FastRTPS + Introspection)
        _generate_static_ts_c(pkg, args.interface_files, _out("ts_c"))
        _generate_static_ts_cpp(pkg, args.interface_files, _out("ts_cpp"))

    return 0


if __name__ == "__main__":
    sys.exit(main())
