"""Bzlmod module extension for ROS 2 auto-discovery."""

load("//ros2/private:ros2_repo.bzl", "ros2_local_repository")

_configure_tag = tag_class(
    attrs = {
        "name": attr.string(
            default = "ros2",
            doc = "Name of the generated external ROS 2 repository.",
        ),
        "install_dir": attr.string(
            default = "",
            doc = "Optional explicit ROS 2 installation directory. If empty, auto-discovered from ROS2_INSTALL_DIR or AMENT_PREFIX_PATH.",
        ),
    },
)

def _ros2_extension_impl(module_ctx):
    configured = {}
    for mod in module_ctx.modules:
        for cfg in mod.tags.configure:
            if cfg.name not in configured or mod.is_root:
                configured[cfg.name] = cfg.install_dir

    if not configured:
        configured["ros2"] = ""

    for name, install_dir in configured.items():
        ros2_local_repository(
            name = name,
            install_dir = install_dir,
        )

    return module_ctx.extension_metadata(reproducible = True)

ros2 = module_extension(
    implementation = _ros2_extension_impl,
    tag_classes = {
        "configure": _configure_tag,
    },
)
