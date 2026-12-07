// A plugin used by the self-test (`TrafficMonitor.exe --smoke-test`). It is
// built with MSVC in CI and with `zig c++` for local runs, so both ABIs are
// exercised against the Zig host.
//
// Variants, chosen with a define:
//   (none)          tm_test.dll: well behaved, API 8, uses the host and
//                   the drawer.
//   TM_CRASH_AV     tm_test_crash_av.dll: access violation in its second
//                   DataRequired().
//   TM_CRASH_THROW  tm_test_crash_throw.dll: throws a C++ exception from
//                   GetItemValueText() after a few frames.
//   TM_CRASH_STACK  tm_test_crash_stack.dll and tm_test_crash_stack2.dll:
//                   endless recursion in the second DataRequired(). Two of
//                   them overflow the same thread's stack one after the
//                   other, which only survives if the host re-arms the
//                   stack guard page after the first.
#include "../../include/PluginInterface.h"
#include <stdio.h>
#include <wchar.h>

#if defined(TM_CRASH_AV)
#define TM_PREFIX L"tm_crash_av"
#elif defined(TM_CRASH_THROW)
#define TM_PREFIX L"tm_crash_throw"
#elif defined(TM_CRASH_STACK)
#define TM_PREFIX L"tm_crash_stack"
#else
#define TM_PREFIX L"tm_test"
#endif

#if defined(TM_CRASH_STACK)
#if defined(_MSC_VER)
#pragma warning(disable : 4717) // recursive on all control paths: on purpose
#endif
// Recursion the compiler cannot turn into a loop: each frame keeps a
// volatile buffer and uses it after the call returns.
static int Deep(int n) {
    volatile char frame[1024];
    frame[0] = (char)n;
    return Deep(n + 1) + frame[0];
}
#endif

static ITrafficMonitor* g_app = nullptr;
static int g_samples = 0;
static int g_clicks = 0;
static wchar_t g_count[32] = L"0";
static wchar_t g_host[64] = L"";

class CountItem : public IPluginItem {
public:
    const wchar_t* GetItemName() const override { return L"Sample count"; }
    const wchar_t* GetItemId() const override { return TM_PREFIX L".count"; }
    const wchar_t* GetItemLableText() const override { return L"Samples"; }
    const wchar_t* GetItemValueText() const override {
#if defined(TM_CRASH_THROW)
        if (g_samples >= 2) throw 42;
#endif
        return g_count;
    }
    const wchar_t* GetItemValueSampleText() const override { return L"0000"; }
    int OnMouseEvent(MouseEventType, int, int, void*, int) override {
        ++g_clicks;
        return 0;
    }
};

// Shows what the host returns for the download speed, so the self-test can
// see that calls back into the host work.
class HostItem : public IPluginItem {
public:
    const wchar_t* GetItemName() const override { return L"Host value"; }
    const wchar_t* GetItemId() const override { return TM_PREFIX L".host"; }
    const wchar_t* GetItemLableText() const override { return L"Host"; }
    const wchar_t* GetItemValueText() const override { return g_host; }
    const wchar_t* GetItemValueSampleText() const override { return L"000.0 KB/s"; }
};

// Draws itself: with the drawer (API 8) when offered, else with GDI.
class DrawItemX : public IPluginItem {
public:
    const wchar_t* GetItemName() const override { return L"Drawn item"; }
    const wchar_t* GetItemId() const override { return TM_PREFIX L".drawn"; }
    const wchar_t* GetItemLableText() const override { return L""; }
    const wchar_t* GetItemValueText() const override { return L""; }
    const wchar_t* GetItemValueSampleText() const override { return L""; }
    bool IsCustomDraw() const override { return true; }
    int GetItemWidth() const override { return 80; }
    bool DrawItemEx(IPluginDrawer* d, int x, int y, int w, int h, bool dark) override {
        if (d->GetAPIVersion() < 1) return false;
        d->FillRect(x, y + h / 4, w * (g_samples % 10 + 1) / 10, h / 2, 0x00C08030, 200);
        d->DrawRectOutLine(x, y + 1, w, h - 2, dark ? 0x00FFFFFF : 0x00000000, 1, false, 80, 3);
        int tw = 0, th = 0;
        d->GetTextExtent(L"Drawn", tw, th);
        d->DrawWindowText(x, y, w, h, L"Drawn", dark ? 0x00FFFFFF : 0x00202020, IPluginDrawer::Alignment::CENTER, false, 255);
        drawn_ex = drawn_ex + 1;
        return tw > 0;
    }
    int drawn_ex = 0;
};

class TestPlugin : public ITMPlugin {
public:
    CountItem count;
    HostItem host;
    DrawItemX drawn;
    MonitorInfo last{};

    IPluginItem* GetItem(int index) override {
        switch (index) {
        case 0: return &count;
        case 1: return &host;
        case 2: return &drawn;
        default: return nullptr;
        }
    }
    void DataRequired() override {
        ++g_samples;
#if defined(TM_CRASH_AV)
        if (g_samples == 2) *(volatile int*)nullptr = 1;
#elif defined(TM_CRASH_STACK)
        if (g_samples == 2) g_samples += Deep(0);
#endif
        swprintf(g_count, 32, L"%d", g_samples);
        if (g_app != nullptr) {
            const wchar_t* s = g_app->GetMonitorValueString(ITrafficMonitor::MI_DOWN, true);
            swprintf(g_host, 64, L"%ls", s ? s : L"(null)");
        }
    }
    const wchar_t* GetInfo(PluginInfoIndex index) override {
        switch (index) {
        case TMI_NAME: return TM_PREFIX L" plugin";
        case TMI_DESCRIPTION: return L"Self-test plugin";
        case TMI_AUTHOR: return L"TrafficMonitor";
        case TMI_VERSION: return L"1.0";
        default: return L"";
        }
    }
    void OnMonitorInfo(const MonitorInfo& info) override { last = info; }
    const wchar_t* GetTooltipInfo() override { return g_count; }
    int GetCommandCount() override { return 1; }
    const wchar_t* GetCommandName(int i) override { return i == 0 ? L"Reset count" : nullptr; }
    void OnPluginCommand(int i, void*, void*) override {
        if (i == 0) g_samples = 0;
    }
    void OnInitialize(ITrafficMonitor* app) override {
        g_app = app;
        // Exercise the host while loading.
        app->GetAPIVersion();
        app->GetDPI(ITrafficMonitor::DPI_MAIN_WND);
        app->GetPluginConfigDir();
    }
};

static TestPlugin g_plugin;

extern "C" __declspec(dllexport) ITMPlugin* TMPluginGetInstance() { return &g_plugin; }
