//! Hand-written Win32 / GDI+ / IP Helper declarations: only what the app
//! uses, with layouts checked against the Windows SDK sizes at compile
//! time where a mistake would corrupt memory.

const std = @import("std");

pub const BOOL = i32;
pub const TRUE: BOOL = 1;
pub const FALSE: BOOL = 0;
pub const HANDLE = *anyopaque;
pub const HWND = *opaque {};
pub const HINSTANCE = *opaque {};
pub const HICON = *opaque {};
pub const HCURSOR = *opaque {};
pub const HBRUSH = *opaque {};
pub const HMENU = *opaque {};
pub const HDC = *opaque {};
pub const HGDIOBJ = *opaque {};
pub const HBITMAP = *opaque {};
pub const HMONITOR = *opaque {};
pub const HKEY = *opaque {};
pub const WPARAM = usize;
pub const LPARAM = isize;
pub const LRESULT = isize;
pub const ATOM = u16;
pub const LPCWSTR = [*:0]const u16;

pub const WNDPROC = *const fn (HWND, u32, WPARAM, LPARAM) callconv(.winapi) LRESULT;

pub const POINT = extern struct { x: i32 = 0, y: i32 = 0 };
pub const SIZE = extern struct { cx: i32 = 0, cy: i32 = 0 };
pub const RECT = extern struct { left: i32 = 0, top: i32 = 0, right: i32 = 0, bottom: i32 = 0 };

pub const GUID = extern struct {
    data1: u32 = 0,
    data2: u16 = 0,
    data3: u16 = 0,
    data4: [8]u8 = @splat(0),
};

pub const WNDCLASSEXW = extern struct {
    cbSize: u32 = @sizeOf(WNDCLASSEXW),
    style: u32 = 0,
    lpfnWndProc: WNDPROC,
    cbClsExtra: i32 = 0,
    cbWndExtra: i32 = 0,
    hInstance: ?HINSTANCE = null,
    hIcon: ?HICON = null,
    hCursor: ?HCURSOR = null,
    hbrBackground: ?HBRUSH = null,
    lpszMenuName: ?LPCWSTR = null,
    lpszClassName: LPCWSTR,
    hIconSm: ?HICON = null,
};

pub const MSG = extern struct {
    hwnd: ?HWND = null,
    message: u32 = 0,
    wParam: WPARAM = 0,
    lParam: LPARAM = 0,
    time: u32 = 0,
    pt: POINT = .{},
    lPrivate: u32 = 0,
};

pub const MONITORINFO = extern struct {
    cbSize: u32 = @sizeOf(MONITORINFO),
    rcMonitor: RECT = .{},
    rcWork: RECT = .{},
    dwFlags: u32 = 0,
};

pub const TRACKMOUSEEVENT = extern struct {
    cbSize: u32 = @sizeOf(TRACKMOUSEEVENT),
    dwFlags: u32,
    hwndTrack: HWND,
    dwHoverTime: u32 = 0,
};

pub const BLENDFUNCTION = extern struct {
    BlendOp: u8 = 0, // AC_SRC_OVER
    BlendFlags: u8 = 0,
    SourceConstantAlpha: u8,
    AlphaFormat: u8 = 1, // AC_SRC_ALPHA
};

pub const BITMAPINFOHEADER = extern struct {
    biSize: u32 = @sizeOf(BITMAPINFOHEADER),
    biWidth: i32,
    biHeight: i32,
    biPlanes: u16 = 1,
    biBitCount: u16 = 32,
    biCompression: u32 = 0, // BI_RGB
    biSizeImage: u32 = 0,
    biXPelsPerMeter: i32 = 0,
    biYPelsPerMeter: i32 = 0,
    biClrUsed: u32 = 0,
    biClrImportant: u32 = 0,
};

pub const BITMAPINFO = extern struct {
    bmiHeader: BITMAPINFOHEADER,
    bmiColors: [1]u32 = .{0},
};

pub const NOTIFYICONDATAW = extern struct {
    cbSize: u32 = @sizeOf(NOTIFYICONDATAW),
    hWnd: ?HWND = null,
    uID: u32 = 0,
    uFlags: u32 = 0,
    uCallbackMessage: u32 = 0,
    hIcon: ?HICON = null,
    szTip: [128]u16 = @splat(0),
    dwState: u32 = 0,
    dwStateMask: u32 = 0,
    szInfo: [256]u16 = @splat(0),
    uVersion: u32 = 0,
    szInfoTitle: [64]u16 = @splat(0),
    dwInfoFlags: u32 = 0,
    guidItem: GUID = .{},
    hBalloonIcon: ?HICON = null,
};

pub const MEMORYSTATUSEX = extern struct {
    dwLength: u32 = @sizeOf(MEMORYSTATUSEX),
    dwMemoryLoad: u32 = 0,
    ullTotalPhys: u64 = 0,
    ullAvailPhys: u64 = 0,
    ullTotalPageFile: u64 = 0,
    ullAvailPageFile: u64 = 0,
    ullTotalVirtual: u64 = 0,
    ullAvailVirtual: u64 = 0,
    ullAvailExtendedVirtual: u64 = 0,
};

pub const FILETIME = extern struct {
    dwLowDateTime: u32 = 0,
    dwHighDateTime: u32 = 0,

    pub fn toU64(ft: FILETIME) u64 {
        return (@as(u64, ft.dwHighDateTime) << 32) | ft.dwLowDateTime;
    }
};

pub const SYSTEMTIME = extern struct {
    wYear: u16 = 0,
    wMonth: u16 = 0,
    wDayOfWeek: u16 = 0,
    wDay: u16 = 0,
    wHour: u16 = 0,
    wMinute: u16 = 0,
    wSecond: u16 = 0,
    wMilliseconds: u16 = 0,
};

// --- IP Helper (netioapi.h) ------------------------------------------------

pub const IF_MAX_STRING_SIZE = 256;
pub const IF_MAX_PHYS_ADDRESS_LENGTH = 32;

/// `InterfaceAndOperStatusFlags`: eight one-bit BOOLEANs in one byte.
pub const IfStatusFlags = packed struct(u8) {
    hardware_interface: bool,
    filter_interface: bool,
    connector_present: bool,
    not_authenticated: bool,
    not_media_connected: bool,
    paused: bool,
    low_power: bool,
    end_point_interface: bool,
};

pub const MIB_IF_ROW2 = extern struct {
    InterfaceLuid: u64,
    InterfaceIndex: u32,
    InterfaceGuid: GUID,
    Alias: [IF_MAX_STRING_SIZE + 1]u16,
    Description: [IF_MAX_STRING_SIZE + 1]u16,
    PhysicalAddressLength: u32,
    PhysicalAddress: [IF_MAX_PHYS_ADDRESS_LENGTH]u8,
    PermanentPhysicalAddress: [IF_MAX_PHYS_ADDRESS_LENGTH]u8,
    Mtu: u32,
    Type: u32,
    TunnelType: i32,
    MediaType: i32,
    PhysicalMediumType: i32,
    AccessType: i32,
    DirectionType: i32,
    InterfaceAndOperStatusFlags: IfStatusFlags,
    OperStatus: i32,
    AdminStatus: i32,
    MediaConnectState: i32,
    NetworkGuid: GUID,
    ConnectionType: i32,
    TransmitLinkSpeed: u64,
    ReceiveLinkSpeed: u64,
    InOctets: u64,
    InUcastPkts: u64,
    InNUcastPkts: u64,
    InDiscards: u64,
    InErrors: u64,
    InUnknownProtos: u64,
    InUcastOctets: u64,
    InMulticastOctets: u64,
    InBroadcastOctets: u64,
    OutOctets: u64,
    OutUcastPkts: u64,
    OutNUcastPkts: u64,
    OutDiscards: u64,
    OutErrors: u64,
    OutUcastOctets: u64,
    OutMulticastOctets: u64,
    OutBroadcastOctets: u64,
    OutQLen: u64,
};

pub const MIB_IF_TABLE2 = extern struct {
    NumEntries: u32,
    Table: [1]MIB_IF_ROW2,

    pub fn rows(t: *const MIB_IF_TABLE2) []const MIB_IF_ROW2 {
        const first: [*]const MIB_IF_ROW2 = @ptrCast(&t.Table);
        return first[0..t.NumEntries];
    }
};

pub const IF_TYPE_SOFTWARE_LOOPBACK = 24;
pub const IF_TYPE_TUNNEL = 131;
pub const IF_OPER_STATUS_UP = 1;

comptime {
    // Sizes from the Windows SDK (x64). A wrong layout here would make
    // GetIfTable2 rows unreadable, so fail the build instead.
    if (@sizeOf(usize) == 8) {
        std.debug.assert(@sizeOf(MIB_IF_ROW2) == 1352);
        std.debug.assert(@offsetOf(MIB_IF_ROW2, "InterfaceAndOperStatusFlags") == 1152);
        std.debug.assert(@offsetOf(MIB_IF_ROW2, "InOctets") == 1208);
        std.debug.assert(@offsetOf(MIB_IF_ROW2, "OutOctets") == 1280);
        std.debug.assert(@offsetOf(MIB_IF_TABLE2, "Table") == 8);
        std.debug.assert(@sizeOf(NOTIFYICONDATAW) == 976);
        std.debug.assert(@sizeOf(WNDCLASSEXW) == 80);
        std.debug.assert(@sizeOf(MSG) == 48);
        std.debug.assert(@sizeOf(MEMORYSTATUSEX) == 64);
    }
}

// --- Constants -----------------------------------------------------------------

pub const WS_POPUP: u32 = 0x80000000;
pub const WS_OVERLAPPED: u32 = 0x00000000;
pub const WS_CAPTION: u32 = 0x00C00000;
pub const WS_SYSMENU: u32 = 0x00080000;
pub const WS_MINIMIZEBOX: u32 = 0x00020000;
pub const CW_USEDEFAULT: i32 = @bitCast(@as(u32, 0x80000000));
pub const WS_EX_TOPMOST: u32 = 0x00000008;
pub const WS_EX_TRANSPARENT: u32 = 0x00000020;
pub const WS_EX_TOOLWINDOW: u32 = 0x00000080;
pub const WS_EX_LAYERED: u32 = 0x00080000;
pub const WS_EX_NOACTIVATE: u32 = 0x08000000;
pub const CS_DBLCLKS: u32 = 0x0008;
pub const GWL_EXSTYLE: i32 = -20;

pub const SW_HIDE = 0;
pub const SW_SHOWNOACTIVATE = 4;
pub const SW_SHOWNORMAL = 1;
pub const SW_RESTORE = 9;

pub const SWP_NOSIZE: u32 = 0x0001;
pub const SWP_NOMOVE: u32 = 0x0002;
pub const SWP_NOZORDER: u32 = 0x0004;
pub const SWP_NOACTIVATE: u32 = 0x0010;
pub const SWP_FRAMECHANGED: u32 = 0x0020;
pub const HWND_TOPMOST: ?HWND = @ptrFromInt(@as(usize, @bitCast(@as(isize, -1))));
pub const HWND_NOTOPMOST: ?HWND = @ptrFromInt(@as(usize, @bitCast(@as(isize, -2))));

pub const WM_CREATE = 0x0001;
pub const WM_DESTROY = 0x0002;
pub const WM_CLOSE = 0x0010;
pub const WM_QUERYENDSESSION = 0x0011;
pub const WM_ENDSESSION = 0x0016;
pub const WM_SETTINGCHANGE = 0x001A;
pub const WM_DISPLAYCHANGE = 0x007E;
pub const WM_NCHITTEST = 0x0084;
pub const WM_TIMER = 0x0113;
pub const WM_COMMAND = 0x0111;
pub const WM_MOUSEMOVE = 0x0200;
pub const WM_LBUTTONDOWN = 0x0201;
pub const WM_LBUTTONUP = 0x0202;
pub const WM_LBUTTONDBLCLK = 0x0203;
pub const WM_RBUTTONUP = 0x0205;
pub const WM_MOUSELEAVE = 0x02A3;
pub const WM_CAPTURECHANGED = 0x0215;
pub const WM_POWERBROADCAST = 0x0218;
pub const WM_DPICHANGED = 0x02E0;
pub const WM_APP = 0x8000;
pub const WM_PAINT = 0x000F;
pub const WM_ERASEBKGND = 0x0014;
pub const WM_SETCURSOR = 0x0020;
pub const WM_KEYDOWN = 0x0100;
pub const WM_MOUSEWHEEL = 0x020A;
pub const WM_NCDESTROY = 0x0082;
pub const WM_ACTIVATE = 0x0006;
pub const PBT_APMRESUMEAUTOMATIC = 0x0012;
pub const PBT_APMRESUMESUSPEND = 0x0007;
pub const HTCLIENT = 1;

pub const TME_LEAVE: u32 = 0x00000002;

pub const MF_STRING: u32 = 0x0000;
pub const MF_GRAYED: u32 = 0x0001;
pub const MF_CHECKED: u32 = 0x0008;
pub const MF_POPUP: u32 = 0x0010;
pub const MF_SEPARATOR: u32 = 0x0800;
pub const MFT_RADIOCHECK: u32 = 0x0200;
pub const TPM_RIGHTBUTTON: u32 = 0x0002;
pub const TPM_RETURNCMD: u32 = 0x0100;
pub const TPM_NONOTIFY: u32 = 0x0080;

pub const NIM_ADD: u32 = 0;
pub const NIM_MODIFY: u32 = 1;
pub const NIM_DELETE: u32 = 2;
pub const NIF_MESSAGE: u32 = 0x1;
pub const NIF_ICON: u32 = 0x2;
pub const NIF_TIP: u32 = 0x4;
pub const NIF_SHOWTIP: u32 = 0x80;
pub const NIF_INFO: u32 = 0x10;
pub const NIIF_INFO: u32 = 0x1;
pub const NIIF_NOSOUND: u32 = 0x10;

pub const MONITOR_DEFAULTTONEAREST: u32 = 2;
pub const MONITOR_DEFAULTTOPRIMARY: u32 = 1;
pub const ULW_ALPHA: u32 = 0x2;
pub const DIB_RGB_COLORS: u32 = 0;
pub const IDC_ARROW: usize = 32512;
pub const IDC_HAND: usize = 32649;
pub const SRCCOPY: u32 = 0x00CC0020;
pub const VK_ESCAPE = 0x1B;
pub const VK_PRIOR = 0x21;
pub const VK_NEXT = 0x22;
pub const VK_HOME = 0x24;
pub const VK_LEFT = 0x25;
pub const VK_UP = 0x26;
pub const VK_RIGHT = 0x27;
pub const VK_DOWN = 0x28;
pub const LOCALE_IFIRSTDAYOFWEEK: u32 = 0x100C;
pub const DWMWA_USE_IMMERSIVE_DARK_MODE: u32 = 20;

pub const PAINTSTRUCT = extern struct {
    hdc: ?HDC = null,
    fErase: BOOL = 0,
    rcPaint: RECT = .{},
    fRestore: BOOL = 0,
    fIncUpdate: BOOL = 0,
    rgbReserved: [32]u8 = @splat(0),
};
pub const IMAGE_ICON: u32 = 1;
pub const LR_DEFAULTCOLOR: u32 = 0;
pub const LR_SHARED: u32 = 0x00008000;
pub const SM_CXSMICON = 49;
pub const SM_CYSMICON = 50;
pub const MB_OK: u32 = 0;
pub const MB_ICONINFORMATION: u32 = 0x40;
pub const MB_YESNO: u32 = 0x4;
pub const IDYES: i32 = 6;
pub const IDNO: i32 = 7;
pub const MB_ICONWARNING: u32 = 0x30;
pub const ERROR_SUCCESS: u32 = 0;
pub const ERROR_ALREADY_EXISTS: u32 = 183;
pub const USER_DEFAULT_SCREEN_DPI = 96;

pub const REG_SZ: u32 = 1;
pub const REG_DWORD: u32 = 4;
pub const RRF_RT_REG_SZ: u32 = 0x00000002;
pub const RRF_RT_REG_DWORD: u32 = 0x00000010;
/// HKEY_CURRENT_USER is ((HKEY)(ULONG_PTR)((LONG)0x80000001)): sign-extended.
pub const HKEY_CURRENT_USER: HKEY = @ptrFromInt(@as(usize, @bitCast(@as(isize, @as(i32, @bitCast(@as(u32, 0x80000001)))))));
pub const HKEY_LOCAL_MACHINE: HKEY = @ptrFromInt(@as(usize, @bitCast(@as(isize, @as(i32, @bitCast(@as(u32, 0x80000002)))))));

/// DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 is ((DPI_AWARENESS_CONTEXT)-4).
pub const DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2: HANDLE = @ptrFromInt(@as(usize, @bitCast(@as(isize, -4))));

pub const QUNS_BUSY = 2;
pub const QUNS_RUNNING_D3D_FULL_SCREEN = 3;
pub const QUNS_PRESENTATION_MODE = 4;

pub inline fn loword(x: anytype) u16 {
    return @truncate(@as(usize, @bitCast(x)));
}
pub inline fn hiword(x: anytype) u16 {
    return @truncate(@as(usize, @bitCast(x)) >> 16);
}
/// GET_X_LPARAM / GET_Y_LPARAM: signed, for multi-monitor coordinates.
pub inline fn xParam(lp: LPARAM) i32 {
    return @as(i16, @bitCast(loword(lp)));
}
pub inline fn yParam(lp: LPARAM) i32 {
    return @as(i16, @bitCast(hiword(lp)));
}

/// Compile-time UTF-16 literal.
pub fn L(comptime s: []const u8) [:0]const u16 {
    return std.unicode.utf8ToUtf16LeStringLiteral(s);
}

// --- kernel32 -------------------------------------------------------------------

pub extern "kernel32" fn GetModuleHandleW(name: ?LPCWSTR) callconv(.winapi) ?HINSTANCE;
pub extern "kernel32" fn GetModuleFileNameW(module: ?HINSTANCE, buf: [*]u16, size: u32) callconv(.winapi) u32;
pub extern "kernel32" fn GetLastError() callconv(.winapi) u32;
pub extern "kernel32" fn GetLocaleInfoEx(locale: ?LPCWSTR, lctype: u32, data: ?[*]u16, len: i32) callconv(.winapi) i32;
pub extern "kernel32" fn GetSystemTimeAsFileTime(ft: *FILETIME) callconv(.winapi) void;
pub extern "kernel32" fn GetSystemTimes(idle: *FILETIME, kernel: *FILETIME, user: *FILETIME) callconv(.winapi) BOOL;
pub extern "kernel32" fn GlobalMemoryStatusEx(buf: *MEMORYSTATUSEX) callconv(.winapi) BOOL;
pub extern "kernel32" fn QueryPerformanceCounter(count: *i64) callconv(.winapi) BOOL;
pub extern "kernel32" fn QueryPerformanceFrequency(freq: *i64) callconv(.winapi) BOOL;
pub extern "kernel32" fn GetLocalTime(t: *SYSTEMTIME) callconv(.winapi) void;
pub extern "kernel32" fn CreateMutexW(attrs: ?*anyopaque, owner: BOOL, name: ?LPCWSTR) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn CloseHandle(h: HANDLE) callconv(.winapi) BOOL;
pub extern "kernel32" fn GetUserDefaultUILanguage() callconv(.winapi) u16;
pub extern "kernel32" fn GetEnvironmentVariableW(name: LPCWSTR, buf: ?[*]u16, size: u32) callconv(.winapi) u32;

// --- user32 ---------------------------------------------------------------------

pub extern "user32" fn RegisterClassExW(*const WNDCLASSEXW) callconv(.winapi) ATOM;
pub extern "user32" fn CreateWindowExW(ex: u32, class: LPCWSTR, title: ?LPCWSTR, style: u32, x: i32, y: i32, w: i32, h: i32, parent: ?HWND, menu: ?HMENU, inst: ?HINSTANCE, param: ?*anyopaque) callconv(.winapi) ?HWND;
pub extern "user32" fn DestroyWindow(hwnd: HWND) callconv(.winapi) BOOL;
pub extern "user32" fn DefWindowProcW(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) callconv(.winapi) LRESULT;
pub extern "user32" fn GetMessageW(msg: *MSG, hwnd: ?HWND, min: u32, max: u32) callconv(.winapi) BOOL;
pub extern "user32" fn TranslateMessage(msg: *const MSG) callconv(.winapi) BOOL;
pub extern "user32" fn DispatchMessageW(msg: *const MSG) callconv(.winapi) LRESULT;
pub extern "user32" fn PostQuitMessage(code: i32) callconv(.winapi) void;
pub extern "user32" fn PostMessageW(hwnd: ?HWND, msg: u32, wp: WPARAM, lp: LPARAM) callconv(.winapi) BOOL;
pub extern "user32" fn ShowWindow(hwnd: HWND, cmd: i32) callconv(.winapi) BOOL;
pub extern "user32" fn IsWindowVisible(hwnd: HWND) callconv(.winapi) BOOL;
pub extern "user32" fn SetWindowPos(hwnd: HWND, after: ?HWND, x: i32, y: i32, cx: i32, cy: i32, flags: u32) callconv(.winapi) BOOL;
pub extern "user32" fn GetWindowRect(hwnd: HWND, rect: *RECT) callconv(.winapi) BOOL;
pub extern "user32" fn SetWindowLongPtrW(hwnd: HWND, index: i32, value: isize) callconv(.winapi) isize;
pub extern "user32" fn GetWindowLongPtrW(hwnd: HWND, index: i32) callconv(.winapi) isize;
pub extern "user32" fn SetTimer(hwnd: ?HWND, id: usize, ms: u32, func: ?*anyopaque) callconv(.winapi) usize;
pub extern "user32" fn KillTimer(hwnd: ?HWND, id: usize) callconv(.winapi) BOOL;
pub extern "user32" fn LoadCursorW(inst: ?HINSTANCE, name: usize) callconv(.winapi) ?HCURSOR;
pub extern "user32" fn LoadImageW(inst: ?HINSTANCE, name: usize, kind: u32, cx: i32, cy: i32, flags: u32) callconv(.winapi) ?HANDLE;
pub extern "user32" fn DestroyIcon(icon: HICON) callconv(.winapi) BOOL;
pub extern "user32" fn GetCursorPos(pt: *POINT) callconv(.winapi) BOOL;
pub extern "user32" fn BeginPaint(hwnd: HWND, ps: *PAINTSTRUCT) callconv(.winapi) ?HDC;
pub extern "user32" fn EndPaint(hwnd: HWND, ps: *const PAINTSTRUCT) callconv(.winapi) BOOL;
pub extern "user32" fn InvalidateRect(hwnd: ?HWND, rect: ?*const RECT, erase: BOOL) callconv(.winapi) BOOL;
pub extern "user32" fn GetClientRect(hwnd: HWND, rect: *RECT) callconv(.winapi) BOOL;
pub extern "user32" fn AdjustWindowRectEx(rect: *RECT, style: u32, menu: BOOL, ex_style: u32) callconv(.winapi) BOOL;
pub extern "user32" fn SetCursor(cursor: ?HCURSOR) callconv(.winapi) ?HCURSOR;
pub extern "user32" fn ScreenToClient(hwnd: HWND, pt: *POINT) callconv(.winapi) BOOL;
pub extern "user32" fn UpdateWindow(hwnd: HWND) callconv(.winapi) BOOL;
pub extern "user32" fn SetWindowTextW(hwnd: HWND, text: LPCWSTR) callconv(.winapi) BOOL;
pub extern "user32" fn IsIconic(hwnd: HWND) callconv(.winapi) BOOL;
pub extern "user32" fn GetAsyncKeyState(vk: i32) callconv(.winapi) i16;
pub const VK_LBUTTON = 0x01;
pub const VK_RBUTTON = 0x02;
pub const SM_SWAPBUTTON = 23;
pub extern "user32" fn SetCapture(hwnd: HWND) callconv(.winapi) ?HWND;
pub extern "user32" fn ReleaseCapture() callconv(.winapi) BOOL;
pub extern "user32" fn GetCapture() callconv(.winapi) ?HWND;
pub extern "user32" fn TrackMouseEvent(tme: *TRACKMOUSEEVENT) callconv(.winapi) BOOL;
pub extern "user32" fn CreatePopupMenu() callconv(.winapi) ?HMENU;
pub extern "user32" fn AppendMenuW(menu: HMENU, flags: u32, id: usize, item: ?LPCWSTR) callconv(.winapi) BOOL;
pub extern "user32" fn TrackPopupMenu(menu: HMENU, flags: u32, x: i32, y: i32, reserved: i32, hwnd: HWND, rect: ?*const RECT) callconv(.winapi) BOOL;
pub extern "user32" fn DestroyMenu(menu: HMENU) callconv(.winapi) BOOL;
pub extern "user32" fn SetForegroundWindow(hwnd: HWND) callconv(.winapi) BOOL;
pub extern "user32" fn MonitorFromWindow(hwnd: HWND, flags: u32) callconv(.winapi) ?HMONITOR;
pub extern "user32" fn MonitorFromPoint(pt: POINT, flags: u32) callconv(.winapi) ?HMONITOR;
pub extern "user32" fn GetMonitorInfoW(mon: HMONITOR, info: *MONITORINFO) callconv(.winapi) BOOL;
pub const MONITORENUMPROC = *const fn (HMONITOR, ?HDC, *RECT, LPARAM) callconv(.winapi) BOOL;
pub extern "user32" fn EnumDisplayMonitors(hdc: ?HDC, clip: ?*const RECT, proc: MONITORENUMPROC, data: LPARAM) callconv(.winapi) BOOL;
pub extern "user32" fn UpdateLayeredWindow(hwnd: HWND, dst: ?HDC, pos: ?*const POINT, size: ?*const SIZE, src: ?HDC, src_pos: ?*const POINT, key: u32, blend: ?*const BLENDFUNCTION, flags: u32) callconv(.winapi) BOOL;
pub extern "user32" fn GetDC(hwnd: ?HWND) callconv(.winapi) ?HDC;
pub extern "user32" fn ReleaseDC(hwnd: ?HWND, hdc: HDC) callconv(.winapi) i32;
pub extern "user32" fn MessageBoxW(hwnd: ?HWND, text: LPCWSTR, caption: LPCWSTR, kind: u32) callconv(.winapi) i32;
pub extern "user32" fn FindWindowW(class: ?LPCWSTR, title: ?LPCWSTR) callconv(.winapi) ?HWND;
pub extern "user32" fn RegisterWindowMessageW(name: LPCWSTR) callconv(.winapi) u32;
pub extern "user32" fn GetSystemMetrics(index: i32) callconv(.winapi) i32;
pub extern "user32" fn GetDoubleClickTime() callconv(.winapi) u32;
pub extern "user32" fn SystemParametersInfoW(action: u32, param: u32, pv: ?*anyopaque, win_ini: u32) callconv(.winapi) BOOL;
/// Whether controls and windows animate (Settings > Accessibility > Visual effects).
pub const SPI_GETCLIENTAREAANIMATION: u32 = 0x1042;

// Present on Windows 10 1607+; resolved at run time so older systems and
// Wine still start.
pub const GetDpiForWindowFn = *const fn (HWND) callconv(.winapi) u32;
pub const SetProcessDpiAwarenessContextFn = *const fn (HANDLE) callconv(.winapi) BOOL;
pub extern "kernel32" fn GetProcAddress(module: HINSTANCE, name: [*:0]const u8) callconv(.winapi) ?*anyopaque;
pub extern "kernel32" fn LoadLibraryW(name: LPCWSTR) callconv(.winapi) ?HINSTANCE;
pub extern "kernel32" fn LoadLibraryExW(name: LPCWSTR, file: ?*anyopaque, flags: u32) callconv(.winapi) ?HINSTANCE;
pub extern "kernel32" fn FreeLibrary(module: HINSTANCE) callconv(.winapi) BOOL;
pub const LOAD_WITH_ALTERED_SEARCH_PATH: u32 = 0x8;
pub extern "kernel32" fn SetErrorMode(mode: u32) callconv(.winapi) u32;
pub const SEM_FAILCRITICALERRORS: u32 = 0x1;
pub const SEM_NOOPENFILEERRORBOX: u32 = 0x8000;

pub const WIN32_FIND_DATAW = extern struct {
    dwFileAttributes: u32 = 0,
    ftCreationTime: FILETIME = .{},
    ftLastAccessTime: FILETIME = .{},
    ftLastWriteTime: FILETIME = .{},
    nFileSizeHigh: u32 = 0,
    nFileSizeLow: u32 = 0,
    dwReserved0: u32 = 0,
    dwReserved1: u32 = 0,
    cFileName: [260]u16 = @splat(0),
    cAlternateFileName: [14]u16 = @splat(0),
};
pub const FILE_ATTRIBUTE_DIRECTORY: u32 = 0x10;
pub const INVALID_HANDLE_VALUE: HANDLE = @ptrFromInt(std.math.maxInt(usize));
pub extern "kernel32" fn FindFirstFileW(pattern: LPCWSTR, data: *WIN32_FIND_DATAW) callconv(.winapi) HANDLE;
pub extern "kernel32" fn FindNextFileW(h: HANDLE, data: *WIN32_FIND_DATAW) callconv(.winapi) BOOL;
pub extern "kernel32" fn CreateDirectoryW(path: LPCWSTR, attrs: ?*anyopaque) callconv(.winapi) BOOL;
pub extern "kernel32" fn FindClose(h: HANDLE) callconv(.winapi) BOOL;

pub extern "gdi32" fn GdiFlush() callconv(.winapi) BOOL;
pub extern "gdi32" fn SetTextColor(dc: HDC, color: u32) callconv(.winapi) u32;
pub extern "gdi32" fn SetBkMode(dc: HDC, mode: i32) callconv(.winapi) i32;
pub const TRANSPARENT: i32 = 1;
pub extern "gdi32" fn CreateFontW(h: i32, w: i32, esc: i32, orient: i32, weight: i32, italic: u32, underline: u32, strike: u32, charset: u32, out_prec: u32, clip_prec: u32, quality: u32, pitch: u32, face: LPCWSTR) callconv(.winapi) ?HGDIOBJ;
pub const FW_NORMAL: i32 = 400;
pub const DEFAULT_CHARSET: u32 = 1;
pub const CLEARTYPE_QUALITY: u32 = 5;

// --- gdi32 ----------------------------------------------------------------------

pub extern "gdi32" fn CreateCompatibleDC(hdc: ?HDC) callconv(.winapi) ?HDC;
pub extern "gdi32" fn DeleteDC(hdc: HDC) callconv(.winapi) BOOL;
pub extern "gdi32" fn BitBlt(dst: HDC, x: i32, y: i32, cx: i32, cy: i32, src: ?HDC, x1: i32, y1: i32, rop: u32) callconv(.winapi) BOOL;
pub extern "gdi32" fn CreateDIBSection(hdc: ?HDC, info: *const BITMAPINFO, usage: u32, bits: *?*anyopaque, section: ?HANDLE, offset: u32) callconv(.winapi) ?HBITMAP;
pub extern "gdi32" fn SelectObject(hdc: HDC, obj: HGDIOBJ) callconv(.winapi) ?HGDIOBJ;
pub extern "gdi32" fn DeleteObject(obj: HGDIOBJ) callconv(.winapi) BOOL;
pub extern "gdi32" fn GetDeviceCaps(hdc: HDC, index: i32) callconv(.winapi) i32;
pub const LOGPIXELSY = 90;

// --- shell32 --------------------------------------------------------------------

pub extern "shell32" fn Shell_NotifyIconW(msg: u32, data: *NOTIFYICONDATAW) callconv(.winapi) BOOL;
pub extern "shell32" fn ShellExecuteW(hwnd: ?HWND, op: ?LPCWSTR, file: LPCWSTR, params: ?LPCWSTR, dir: ?LPCWSTR, show: i32) callconv(.winapi) ?HINSTANCE;
pub extern "shell32" fn SHQueryUserNotificationState(state: *i32) callconv(.winapi) i32;

// --- iphlpapi -------------------------------------------------------------------

pub extern "iphlpapi" fn GetIfTable2(table: *?*MIB_IF_TABLE2) callconv(.winapi) u32;
pub extern "iphlpapi" fn FreeMibTable(mem: *anyopaque) callconv(.winapi) void;

// --- advapi32 -------------------------------------------------------------------

pub extern "advapi32" fn RegGetValueW(key: HKEY, sub: ?LPCWSTR, value: ?LPCWSTR, flags: u32, kind: ?*u32, data: ?*anyopaque, size: ?*u32) callconv(.winapi) u32;
pub extern "advapi32" fn RegSetKeyValueW(key: HKEY, sub: ?LPCWSTR, value: ?LPCWSTR, kind: u32, data: ?*const anyopaque, size: u32) callconv(.winapi) u32;
pub extern "advapi32" fn RegDeleteKeyValueW(key: HKEY, sub: ?LPCWSTR, value: ?LPCWSTR) callconv(.winapi) u32;

// --- dwmapi ---------------------------------------------------------------------

pub extern "dwmapi" fn DwmSetWindowAttribute(hwnd: HWND, attr: u32, value: *const anyopaque, size: u32) callconv(.winapi) i32;
pub extern "dwmapi" fn DwmGetColorizationColor(color: *u32, opaque_blend: *BOOL) callconv(.winapi) i32;

// --- GDI+ flat API ----------------------------------------------------------------

// --- Taskbar window ----------------------------------------------------------

pub const WS_CHILD: u32 = 0x40000000;
pub const WS_VISIBLE: u32 = 0x10000000;
pub const WS_CLIPSIBLINGS: u32 = 0x04000000;
pub const GWL_STYLE: i32 = -16;
pub const HWND_TOP: ?HWND = null;
pub const LOGPIXELSX: i32 = 88;
pub const SWP_SHOWWINDOW: u32 = 0x0040;
pub const PROCESS_TERMINATE: u32 = 0x0001;
pub const SYNCHRONIZE: u32 = 0x00100000;
pub const WAIT_OBJECT_0: u32 = 0;
pub const WM_RBUTTONDOWN = 0x0204;

pub const OSVERSIONINFOW = extern struct {
    dwOSVersionInfoSize: u32 = @sizeOf(OSVERSIONINFOW),
    dwMajorVersion: u32 = 0,
    dwMinorVersion: u32 = 0,
    dwBuildNumber: u32 = 0,
    dwPlatformId: u32 = 0,
    szCSDVersion: [128]u16 = @splat(0),
};

pub const STARTUPINFOW = extern struct {
    cb: u32 = @sizeOf(STARTUPINFOW),
    lpReserved: ?LPCWSTR = null,
    lpDesktop: ?LPCWSTR = null,
    lpTitle: ?LPCWSTR = null,
    dwX: u32 = 0,
    dwY: u32 = 0,
    dwXSize: u32 = 0,
    dwYSize: u32 = 0,
    dwXCountChars: u32 = 0,
    dwYCountChars: u32 = 0,
    dwFillAttribute: u32 = 0,
    dwFlags: u32 = 0,
    wShowWindow: u16 = 0,
    cbReserved2: u16 = 0,
    lpReserved2: ?*anyopaque = null,
    hStdInput: ?HANDLE = null,
    hStdOutput: ?HANDLE = null,
    hStdError: ?HANDLE = null,
};

pub const PROCESS_INFORMATION = extern struct {
    hProcess: ?HANDLE = null,
    hThread: ?HANDLE = null,
    dwProcessId: u32 = 0,
    dwThreadId: u32 = 0,
};

pub extern "user32" fn SetParent(child: HWND, parent: ?HWND) callconv(.winapi) ?HWND;
pub extern "user32" fn GetParent(hwnd: HWND) callconv(.winapi) ?HWND;
pub extern "user32" fn FindWindowExW(parent: ?HWND, after: ?HWND, class: ?LPCWSTR, title: ?LPCWSTR) callconv(.winapi) ?HWND;
pub extern "user32" fn IsWindow(hwnd: ?HWND) callconv(.winapi) BOOL;
pub extern "user32" fn GetWindowThreadProcessId(hwnd: HWND, pid: ?*u32) callconv(.winapi) u32;
pub extern "user32" fn GetForegroundWindow() callconv(.winapi) ?HWND;
pub extern "user32" fn MoveWindow(hwnd: HWND, x: i32, y: i32, cx: i32, cy: i32, repaint: BOOL) callconv(.winapi) BOOL;
pub extern "ntdll" fn RtlGetVersion(info: *OSVERSIONINFOW) callconv(.winapi) i32;
pub extern "kernel32" fn OpenProcess(access: u32, inherit: BOOL, pid: u32) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn TerminateProcess(h: HANDLE, code: u32) callconv(.winapi) BOOL;
pub extern "kernel32" fn WaitForSingleObject(h: HANDLE, ms: u32) callconv(.winapi) u32;
pub extern "kernel32" fn CreateProcessW(app: ?LPCWSTR, cmd: ?[*:0]u16, pattrs: ?*anyopaque, tattrs: ?*anyopaque, inherit: BOOL, flags: u32, env: ?*anyopaque, dir: ?LPCWSTR, si: *STARTUPINFOW, pi: *PROCESS_INFORMATION) callconv(.winapi) BOOL;

// --- Crash reports -----------------------------------------------------------

pub const STD_ERROR_HANDLE: u32 = @bitCast(@as(i32, -12));
pub const THREAD_SUSPEND_RESUME: u32 = 0x0002;
pub const THREAD_GET_CONTEXT: u32 = 0x0008;
pub const ThreadProc = *const fn (?*anyopaque) callconv(.winapi) u32;
pub extern "kernel32" fn GetStdHandle(which: u32) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn OpenThread(access: u32, inherit: BOOL, tid: u32) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn SuspendThread(h: HANDLE) callconv(.winapi) u32;
pub extern "kernel32" fn ResumeThread(h: HANDLE) callconv(.winapi) u32;
pub extern "kernel32" fn GetThreadContext(h: HANDLE, ctx: *std.os.windows.CONTEXT) callconv(.winapi) BOOL;
pub extern "kernel32" fn CreateThread(attrs: ?*anyopaque, stack: usize, start: ThreadProc, param: ?*anyopaque, flags: u32, tid: ?*u32) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn ExitProcess(code: u32) callconv(.winapi) noreturn;
pub extern "kernel32" fn Sleep(ms: u32) callconv(.winapi) void;

pub const EXCEPTION_RECORD = extern struct {
    ExceptionCode: u32,
    ExceptionFlags: u32,
    ExceptionRecord: ?*EXCEPTION_RECORD,
    ExceptionAddress: ?*anyopaque,
    NumberParameters: u32,
    ExceptionInformation: [15]usize,
};
pub const EXCEPTION_POINTERS = extern struct {
    ExceptionRecord: *EXCEPTION_RECORD,
    ContextRecord: *anyopaque,
};
pub const MINIDUMP_EXCEPTION_INFORMATION = extern struct {
    ThreadId: u32 align(4),
    ExceptionPointers: *EXCEPTION_POINTERS align(4),
    ClientPointers: BOOL align(4),
};
pub const TopLevelFilter = *const fn (*EXCEPTION_POINTERS) callconv(.winapi) i32;
pub const MiniDumpWriteDumpFn = *const fn (process: HANDLE, pid: u32, file: HANDLE, kind: u32, exc: ?*const MINIDUMP_EXCEPTION_INFORMATION, user: ?*anyopaque, cb: ?*anyopaque) callconv(.winapi) BOOL;
pub const EXCEPTION_EXECUTE_HANDLER: i32 = 1;
pub const MiniDumpWithThreadInfo: u32 = 0x1000;
pub const MiniDumpWithIndirectlyReferencedMemory: u32 = 0x40;
pub const GENERIC_WRITE: u32 = 0x40000000;
pub const FILE_APPEND_DATA: u32 = 0x0004;
pub const FILE_SHARE_READ: u32 = 0x1;
pub const CREATE_ALWAYS: u32 = 2;
pub const OPEN_ALWAYS: u32 = 4;
pub const FILE_ATTRIBUTE_NORMAL: u32 = 0x80;
pub const GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS: u32 = 0x4;
pub const GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT: u32 = 0x2;

pub extern "kernel32" fn SetUnhandledExceptionFilter(f: ?TopLevelFilter) callconv(.winapi) ?TopLevelFilter;
pub extern "kernel32" fn CreateFileW(name: LPCWSTR, access: u32, share: u32, sa: ?*anyopaque, disposition: u32, flags: u32, template: ?HANDLE) callconv(.winapi) HANDLE;
pub extern "kernel32" fn WriteFile(h: HANDLE, buf: [*]const u8, len: u32, written: ?*u32, overlapped: ?*anyopaque) callconv(.winapi) BOOL;
pub extern "kernel32" fn GetModuleHandleExW(flags: u32, name: ?*const anyopaque, module: *?HINSTANCE) callconv(.winapi) BOOL;
pub extern "kernel32" fn GetCurrentProcess() callconv(.winapi) HANDLE;
pub extern "kernel32" fn GetProcessTimes(process: HANDLE, creation: *FILETIME, exit: *FILETIME, kernel: *FILETIME, user: *FILETIME) callconv(.winapi) BOOL;
pub extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
pub extern "kernel32" fn GetCurrentThreadId() callconv(.winapi) u32;

// --- Temperature helper: driver, named pipe, scheduled task, PDH ------------

pub const GENERIC_READ: u32 = 0x80000000;
pub const OPEN_EXISTING: u32 = 3;
pub const FILE_SHARE_WRITE: u32 = 0x2;
pub const FILE_SHARE_DELETE: u32 = 0x4;
pub const FILE_FLAG_OVERLAPPED: u32 = 0x40000000;
pub const PIPE_ACCESS_DUPLEX: u32 = 0x3;
pub const FILE_FLAG_FIRST_PIPE_INSTANCE: u32 = 0x00080000;
pub const PIPE_TYPE_MESSAGE: u32 = 0x4;
pub const PIPE_READMODE_MESSAGE: u32 = 0x2;
pub const PIPE_REJECT_REMOTE_CLIENTS: u32 = 0x8;
pub const SECURITY_SQOS_PRESENT: u32 = 0x00100000;
pub const SECURITY_IDENTIFICATION: u32 = 0x00010000;
pub const ERROR_FILE_NOT_FOUND: u32 = 2;
pub const ERROR_ACCESS_DENIED: u32 = 5;
pub const ERROR_BROKEN_PIPE: u32 = 109;
pub const ERROR_INSUFFICIENT_BUFFER: u32 = 122;
pub const ERROR_PIPE_BUSY: u32 = 231;
pub const ERROR_MORE_DATA: u32 = 234;
pub const ERROR_PIPE_CONNECTED: u32 = 535;
pub const ERROR_IO_PENDING: u32 = 997;
pub const WAIT_TIMEOUT: u32 = 258;
pub const TOKEN_QUERY: u32 = 0x8;
pub const TokenUser: u32 = 1;
pub const TokenElevation: u32 = 20;
pub const PROCESS_QUERY_LIMITED_INFORMATION: u32 = 0x1000;
pub const CREATE_NO_WINDOW: u32 = 0x08000000;
pub const STARTF_USESHOWWINDOW: u32 = 0x1;
pub const SEE_MASK_NOCLOSEPROCESS: u32 = 0x40;
pub const SEE_MASK_NOASYNC: u32 = 0x100;
pub const SEE_MASK_FLAG_NO_UI: u32 = 0x400;
pub const SDDL_REVISION_1: u32 = 1;
pub const PDH_FMT_DOUBLE: u32 = 0x200;
pub const PDH_MORE_DATA: u32 = 0x800007D2;
pub const STILL_ACTIVE: u32 = 259;

pub const OVERLAPPED = extern struct {
    Internal: usize = 0,
    InternalHigh: usize = 0,
    Offset: u32 = 0,
    OffsetHigh: u32 = 0,
    hEvent: ?HANDLE = null,
};

pub const SECURITY_ATTRIBUTES = extern struct {
    nLength: u32 = @sizeOf(SECURITY_ATTRIBUTES),
    lpSecurityDescriptor: ?*anyopaque = null,
    bInheritHandle: BOOL = FALSE,
};

pub const SHELLEXECUTEINFOW = extern struct {
    cbSize: u32 = @sizeOf(SHELLEXECUTEINFOW),
    fMask: u32 = 0,
    hwnd: ?HWND = null,
    lpVerb: ?LPCWSTR = null,
    lpFile: ?LPCWSTR = null,
    lpParameters: ?LPCWSTR = null,
    lpDirectory: ?LPCWSTR = null,
    nShow: i32 = 0,
    hInstApp: ?HINSTANCE = null,
    lpIDList: ?*anyopaque = null,
    lpClass: ?LPCWSTR = null,
    hkeyClass: ?HKEY = null,
    dwHotKey: u32 = 0,
    hIconOrMonitor: ?HANDLE = null,
    hProcess: ?HANDLE = null,
};

pub const SID_AND_ATTRIBUTES = extern struct { Sid: *anyopaque, Attributes: u32 };

pub const PDH_FMT_COUNTERVALUE_ITEM_W = extern struct {
    szName: [*:0]u16,
    CStatus: u32,
    doubleValue: f64,
};

pub extern "kernel32" fn ReadFile(h: HANDLE, buf: [*]u8, len: u32, read: ?*u32, overlapped: ?*OVERLAPPED) callconv(.winapi) BOOL;
pub extern "kernel32" fn GetFileSizeEx(h: HANDLE, size: *i64) callconv(.winapi) BOOL;
pub extern "kernel32" fn DeleteFileW(name: LPCWSTR) callconv(.winapi) BOOL;
pub extern "kernel32" fn DeviceIoControl(h: HANDLE, code: u32, in: ?*const anyopaque, in_len: u32, out: ?*anyopaque, out_len: u32, returned: ?*u32, overlapped: ?*OVERLAPPED) callconv(.winapi) BOOL;
pub extern "kernel32" fn CreateNamedPipeW(name: LPCWSTR, open_mode: u32, pipe_mode: u32, max_instances: u32, out_size: u32, in_size: u32, timeout: u32, sa: ?*SECURITY_ATTRIBUTES) callconv(.winapi) HANDLE;
pub extern "kernel32" fn ConnectNamedPipe(h: HANDLE, overlapped: ?*OVERLAPPED) callconv(.winapi) BOOL;
pub extern "kernel32" fn DisconnectNamedPipe(h: HANDLE) callconv(.winapi) BOOL;
pub extern "kernel32" fn SetNamedPipeHandleState(h: HANDLE, mode: ?*u32, max_count: ?*u32, timeout: ?*u32) callconv(.winapi) BOOL;
pub extern "kernel32" fn GetNamedPipeServerProcessId(h: HANDLE, pid: *u32) callconv(.winapi) BOOL;
pub extern "kernel32" fn GetNamedPipeClientProcessId(h: HANDLE, pid: *u32) callconv(.winapi) BOOL;
pub extern "kernel32" fn TransactNamedPipe(h: HANDLE, in: [*]const u8, in_len: u32, out: [*]u8, out_len: u32, read: ?*u32, overlapped: ?*OVERLAPPED) callconv(.winapi) BOOL;
pub extern "kernel32" fn CreateEventW(sa: ?*anyopaque, manual: BOOL, initial: BOOL, name: ?LPCWSTR) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn GetOverlappedResult(h: HANDLE, overlapped: *OVERLAPPED, transferred: *u32, wait: BOOL) callconv(.winapi) BOOL;
pub extern "kernel32" fn CancelIo(h: HANDLE) callconv(.winapi) BOOL;
pub extern "kernel32" fn ResetEvent(h: HANDLE) callconv(.winapi) BOOL;
pub extern "kernel32" fn QueryFullProcessImageNameW(h: HANDLE, flags: u32, name: [*]u16, size: *u32) callconv(.winapi) BOOL;
pub extern "kernel32" fn LocalFree(mem: ?*anyopaque) callconv(.winapi) ?*anyopaque;
pub extern "kernel32" fn GetCurrentThread() callconv(.winapi) HANDLE;
pub extern "kernel32" fn SetThreadAffinityMask(h: HANDLE, mask: usize) callconv(.winapi) usize;
pub extern "kernel32" fn GetActiveProcessorCount(group: u16) callconv(.winapi) u32;
pub extern "kernel32" fn GetExitCodeProcess(h: HANDLE, code: *u32) callconv(.winapi) BOOL;
pub extern "kernel32" fn GetSystemDirectoryW(buf: [*]u16, size: u32) callconv(.winapi) u32;
pub extern "advapi32" fn OpenProcessToken(process: HANDLE, access: u32, token: *HANDLE) callconv(.winapi) BOOL;
pub extern "advapi32" fn GetTokenInformation(token: HANDLE, class: u32, info: ?*anyopaque, len: u32, ret_len: *u32) callconv(.winapi) BOOL;
pub extern "advapi32" fn ConvertSidToStringSidW(sid: *anyopaque, out: *?[*:0]u16) callconv(.winapi) BOOL;
pub extern "advapi32" fn ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl: LPCWSTR, revision: u32, sd: *?*anyopaque, size: ?*u32) callconv(.winapi) BOOL;
pub extern "shell32" fn ShellExecuteExW(info: *SHELLEXECUTEINFOW) callconv(.winapi) BOOL;
pub extern "pdh" fn PdhOpenQueryW(source: ?LPCWSTR, user: usize, query: *?*anyopaque) callconv(.winapi) u32;
pub extern "pdh" fn PdhAddEnglishCounterW(query: *anyopaque, path: LPCWSTR, user: usize, counter: *?*anyopaque) callconv(.winapi) u32;
pub extern "pdh" fn PdhCollectQueryData(query: *anyopaque) callconv(.winapi) u32;
pub extern "pdh" fn PdhGetFormattedCounterArrayW(counter: *anyopaque, format: u32, size: *u32, count: *u32, items: ?[*]PDH_FMT_COUNTERVALUE_ITEM_W) callconv(.winapi) u32;
pub extern "pdh" fn PdhCloseQuery(query: *anyopaque) callconv(.winapi) u32;

/// CTL_CODE(type, function, METHOD_BUFFERED, FILE_ANY_ACCESS)
pub fn ctlCode(device_type: u32, function: u32) u32 {
    return (device_type << 16) | (function << 2);
}

// --- Update check (WinHTTP) ---------------------------------------------------

pub const HINTERNET = *opaque {};
pub const SRWLOCK = extern struct { ptr: ?*anyopaque = null };
pub extern "kernel32" fn AcquireSRWLockExclusive(lock: *SRWLOCK) callconv(.winapi) void;
pub extern "kernel32" fn ReleaseSRWLockExclusive(lock: *SRWLOCK) callconv(.winapi) void;
pub const WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY: u32 = 4;
pub const WINHTTP_ACCESS_TYPE_DEFAULT_PROXY: u32 = 0;
pub const WINHTTP_FLAG_SECURE: u32 = 0x00800000;
pub const WINHTTP_QUERY_STATUS_CODE: u32 = 19;
pub const WINHTTP_QUERY_FLAG_NUMBER: u32 = 0x20000000;
pub const WINHTTP_OPTION_REDIRECT_POLICY: u32 = 88;
pub const WINHTTP_OPTION_REDIRECT_POLICY_NEVER: u32 = 0;
pub const INTERNET_DEFAULT_HTTPS_PORT: u16 = 443;
pub const WM_USER: u32 = 0x0400;
pub const NIN_BALLOONUSERCLICK: u32 = WM_USER + 5;
pub extern "winhttp" fn WinHttpOpen(agent: ?LPCWSTR, access: u32, proxy: ?LPCWSTR, bypass: ?LPCWSTR, flags: u32) callconv(.winapi) ?HINTERNET;
pub extern "winhttp" fn WinHttpConnect(session: HINTERNET, server: LPCWSTR, port: u16, reserved: u32) callconv(.winapi) ?HINTERNET;
pub extern "winhttp" fn WinHttpOpenRequest(connect: HINTERNET, verb: ?LPCWSTR, object: ?LPCWSTR, version: ?LPCWSTR, referrer: ?LPCWSTR, accept: ?*const ?LPCWSTR, flags: u32) callconv(.winapi) ?HINTERNET;
pub extern "winhttp" fn WinHttpSendRequest(req: HINTERNET, headers: ?LPCWSTR, headers_len: u32, optional: ?*anyopaque, optional_len: u32, total_len: u32, context: usize) callconv(.winapi) BOOL;
pub extern "winhttp" fn WinHttpReceiveResponse(req: HINTERNET, reserved: ?*anyopaque) callconv(.winapi) BOOL;
pub extern "winhttp" fn WinHttpQueryHeaders(req: HINTERNET, info: u32, name: ?LPCWSTR, buf: ?*anyopaque, len: *u32, index: ?*u32) callconv(.winapi) BOOL;
pub extern "winhttp" fn WinHttpReadData(req: HINTERNET, buf: [*]u8, len: u32, read: *u32) callconv(.winapi) BOOL;
pub extern "winhttp" fn WinHttpSetTimeouts(h: HINTERNET, resolve: i32, connect: i32, send: i32, receive: i32) callconv(.winapi) BOOL;
pub extern "winhttp" fn WinHttpSetOption(h: HINTERNET, option: u32, buf: ?*const anyopaque, len: u32) callconv(.winapi) BOOL;
pub extern "winhttp" fn WinHttpCloseHandle(h: HINTERNET) callconv(.winapi) BOOL;

pub const gdip = struct {
    pub const Status = i32;
    pub const Ok: Status = 0;
    pub const Graphics = opaque {};
    pub const Image = opaque {};
    pub const Bitmap = opaque {};
    pub const Brush = opaque {};
    pub const Pen = opaque {};
    pub const Path = opaque {};
    pub const FontFamily = opaque {};
    pub const Font = opaque {};
    pub const StringFormat = opaque {};
    pub const FontCollection = opaque {};

    pub const PointF = extern struct { x: f32, y: f32 };
    pub const RectF = extern struct { x: f32 = 0, y: f32 = 0, w: f32 = 0, h: f32 = 0 };

    pub const StartupInput = extern struct {
        GdiplusVersion: u32 = 1,
        DebugEventCallback: ?*anyopaque = null,
        SuppressBackgroundThread: BOOL = FALSE,
        SuppressExternalCodecs: BOOL = FALSE,
    };

    pub const PixelFormat32bppPARGB: i32 = 0xE200B;
    pub const SmoothingModeAntiAlias: i32 = 4;
    pub const TextRenderingHintAntiAlias: i32 = 4;
    pub const TextRenderingHintAntiAliasGridFit: i32 = 3;
    pub const UnitPixel: i32 = 2;
    pub const FillModeAlternate: i32 = 0;
    pub const FontStyleRegular: i32 = 0;
    pub const FontStyleBold: i32 = 1;
    pub const StringAlignmentNear: i32 = 0;
    pub const StringAlignmentCenter: i32 = 1;
    pub const StringAlignmentFar: i32 = 2;
    pub const StringFormatFlagsNoWrap: i32 = 0x1000;
    pub const StringFormatFlagsNoClip: i32 = 0x4000;
    pub const WrapModeTileFlipXY: i32 = 3;
    pub const CompositingQualityHighQuality: i32 = 2;
    pub const PixelOffsetModeHalf: i32 = 4;

    pub extern "gdiplus" fn GdiplusStartup(token: *usize, input: *const StartupInput, output: ?*anyopaque) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdiplusShutdown(token: usize) callconv(.winapi) void;
    pub extern "gdiplus" fn GdipCreateBitmapFromScan0(w: i32, h: i32, stride: i32, format: i32, scan0: ?*anyopaque, bitmap: *?*Bitmap) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipGetImageGraphicsContext(image: *Image, g: *?*Graphics) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipDisposeImage(image: *Image) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipDeleteGraphics(g: *Graphics) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipCreateFromHDC(dc: HDC, g: *?*Graphics) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipSetSmoothingMode(g: *Graphics, mode: i32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipSetTextRenderingHint(g: *Graphics, mode: i32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipSetPixelOffsetMode(g: *Graphics, mode: i32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipGraphicsClear(g: *Graphics, argb: u32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipCreateSolidFill(argb: u32, brush: *?*Brush) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipCreateLineBrush(p1: *const PointF, p2: *const PointF, c1: u32, c2: u32, wrap: i32, brush: *?*Brush) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipDeleteBrush(brush: *Brush) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipCreatePen1(argb: u32, width: f32, unit: i32, pen: *?*Pen) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipDeletePen(pen: *Pen) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipCreatePath(fill_mode: i32, path: *?*Path) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipDeletePath(path: *Path) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipAddPathArc(path: *Path, x: f32, y: f32, w: f32, h: f32, start: f32, sweep: f32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipAddPathLine(path: *Path, x1: f32, y1: f32, x2: f32, y2: f32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipAddPathPolygon(path: *Path, points: [*]const PointF, count: i32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipClosePathFigure(path: *Path) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipFillPath(g: *Graphics, brush: *Brush, path: *Path) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipDrawPath(g: *Graphics, pen: *Pen, path: *Path) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipFillRectangle(g: *Graphics, brush: *Brush, x: f32, y: f32, w: f32, h: f32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipFillPolygon(g: *Graphics, brush: *Brush, points: [*]const PointF, count: i32, fill_mode: i32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipDrawLines(g: *Graphics, pen: *Pen, points: [*]const PointF, count: i32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipSetClipPath(g: *Graphics, path: *Path, mode: i32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipResetClip(g: *Graphics) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipCreateFontFamilyFromName(name: LPCWSTR, collection: ?*FontCollection, family: *?*FontFamily) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipGetGenericFontFamilySansSerif(family: *?*FontFamily) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipDeleteFontFamily(family: *FontFamily) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipCreateFont(family: *const FontFamily, size: f32, style: i32, unit: i32, font: *?*Font) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipDeleteFont(font: *Font) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipCreateStringFormat(flags: i32, lang: u16, format: *?*StringFormat) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipDeleteStringFormat(format: *StringFormat) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipSetStringFormatAlign(format: *StringFormat, al: i32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipSetStringFormatLineAlign(format: *StringFormat, al: i32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipDrawString(g: *Graphics, str: [*]const u16, len: i32, font: *const Font, rect: *const RectF, format: ?*const StringFormat, brush: *const Brush) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipFlush(g: *Graphics, intent: i32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipSetClipRectI(g: *Graphics, x: i32, y: i32, w: i32, h: i32, mode: i32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipFillRectangleI(g: *Graphics, brush: *Brush, x: i32, y: i32, w: i32, h: i32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipDrawRectangleI(g: *Graphics, pen: *Pen, x: i32, y: i32, w: i32, h: i32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipDrawLineI(g: *Graphics, pen: *Pen, x1: i32, y1: i32, x2: i32, y2: i32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipSetPenDashStyle(pen: *Pen, style: i32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipCreateBitmapFromHBITMAP(hbm: *anyopaque, pal: ?*anyopaque, bitmap: *?*Bitmap) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipCreateBitmapFromHICON(hicon: *anyopaque, bitmap: *?*Bitmap) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipGetImageWidth(image: *Image, w: *u32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipGetImageHeight(image: *Image, h: *u32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipDrawImageRectI(g: *Graphics, image: *Image, x: i32, y: i32, w: i32, h: i32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipSetCompositingMode(g: *Graphics, mode: i32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipAddPathCurve2(path: *Path, points: [*]const PointF, count: i32, tension: f32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipTranslateWorldTransform(g: *Graphics, dx: f32, dy: f32, order: i32) callconv(.winapi) Status;
    pub extern "gdiplus" fn GdipResetWorldTransform(g: *Graphics) callconv(.winapi) Status;
    pub const MatrixOrderPrepend: i32 = 0;
    pub extern "gdiplus" fn GdipSaveImageToFile(image: *Image, filename: LPCWSTR, encoder: *const GUID, params: ?*anyopaque) callconv(.winapi) Status;
    pub const PixelFormat32bppARGB: i32 = 0x26200A;
    pub const DashStyleDot: i32 = 2;
    pub const CombineModeReplace: i32 = 0;
    pub const CombineModeIntersect: i32 = 1;
    pub const FlushIntentionSync: i32 = 1;
    pub extern "gdiplus" fn GdipMeasureString(g: *Graphics, str: [*]const u16, len: i32, font: *const Font, layout: *const RectF, format: ?*const StringFormat, bbox: *RectF, fitted: ?*i32, lines: ?*i32) callconv(.winapi) Status;
};

test "struct layouts match the SDK" {
    // The comptime block above does the real checking; this test makes
    // sure it is compiled for the test target.
    try std.testing.expectEqual(@as(usize, 1352), @sizeOf(MIB_IF_ROW2));
    try std.testing.expectEqual(@as(usize, 276), @sizeOf(OSVERSIONINFOW));
    try std.testing.expectEqual(@as(usize, 104), @sizeOf(STARTUPINFOW));
    try std.testing.expectEqual(@as(usize, 24), @sizeOf(PROCESS_INFORMATION));
    try std.testing.expectEqual(@as(usize, 152), @sizeOf(EXCEPTION_RECORD));
    // MINIDUMP_EXCEPTION_INFORMATION is declared with pack(4) in dbghelp.h.
    try std.testing.expectEqual(@as(usize, 16), @sizeOf(MINIDUMP_EXCEPTION_INFORMATION));
    try std.testing.expectEqual(@as(usize, 32), @sizeOf(OVERLAPPED));
    try std.testing.expectEqual(@as(usize, 24), @sizeOf(SECURITY_ATTRIBUTES));
    try std.testing.expectEqual(@as(usize, 112), @sizeOf(SHELLEXECUTEINFOW));
    try std.testing.expectEqual(@as(usize, 24), @sizeOf(PDH_FMT_COUNTERVALUE_ITEM_W));
    // PawnIO: IOCTL_PIO_LOAD_BINARY = CTL_CODE(41394, 0x821, ...)
    try std.testing.expectEqual(@as(u32, 0xA1B22084), ctlCode(41394, 0x821));
    try std.testing.expectEqual(@as(u16, 0xFFFF), loword(@as(isize, -1)));
    try std.testing.expectEqual(@as(i32, -5), xParam(@as(LPARAM, 0x0000FFFB)));
    try std.testing.expectEqual(@as(usize, 0xFFFFFFFF80000001), @intFromPtr(HKEY_CURRENT_USER));
}
