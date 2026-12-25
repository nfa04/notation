mkdir -p /run/dbus /var/run/dbus; [ -S /run/dbus/system_bus_socket ] || { rm -f /run/dbus/pid; dbus-daemon --system --fork; }; ls -la /run/dbus/system_bus_socket /var/run/dbus/system_bus_socket
