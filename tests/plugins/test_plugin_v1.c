/* An API version 1 plugin written in C with hand-made function tables that
 * end where version 1 ends. Every slot after that points to a function
 * that crashes, so a host that calls a method the plugin's version does not
 * have switches the plugin off, and the self-test sees it. */
#include <stddef.h>
#include <windows.h>

typedef unsigned short wchar;
typedef struct Item Item;
typedef struct Plugin Plugin;
struct Item { void* const* vtable; };
struct Plugin { void* const* vtable; };

static void boom(void) { *(volatile int*)0 = 1; }

static const wchar* item_name(const Item* i) { (void)i; return (const wchar*)L"Old item"; }
static const wchar* item_id(const Item* i) { (void)i; return (const wchar*)L"tm_v1.item"; }
static const wchar* item_label(const Item* i) { (void)i; return (const wchar*)L"V1"; }
static const wchar* item_value(const Item* i) { (void)i; return (const wchar*)L"ok"; }
static const wchar* item_sample(const Item* i) { (void)i; return (const wchar*)L"ok"; }
static int item_custom(const Item* i) { (void)i; return 0; }
static int item_width(const Item* i) { (void)i; return 0; }
static void item_draw(Item* i, void* dc, int x, int y, int w, int h, int dark) { (void)i; (void)dc; (void)x; (void)y; (void)w; (void)h; (void)dark; }

/* A second item that draws itself with GDI, the only way before API 8. */
static const wchar* drawn_name(const Item* i) { (void)i; return (const wchar*)L"Old drawn item"; }
static const wchar* drawn_id(const Item* i) { (void)i; return (const wchar*)L"tm_v1.drawn"; }
static const wchar* empty(const Item* i) { (void)i; return (const wchar*)L""; }
static int drawn_custom(const Item* i) { (void)i; return 1; }
static int drawn_width(const Item* i) { (void)i; return 60; }
static void drawn_draw(Item* i, void* dc, int x, int y, int w, int h, int dark) {
    (void)i;
    RECT r = { x, y + h / 4, x + w / 2, y + h - h / 4 };
    HBRUSH b = CreateSolidBrush(dark ? RGB(80, 200, 120) : RGB(20, 140, 60));
    FillRect((HDC)dc, &r, b);
    DeleteObject(b);
    TextOutW((HDC)dc, x + w / 2 + 4, y + 2, L"GDI", 3);
}

static void* const drawn_vtable[] = {
    (void*)drawn_name, (void*)drawn_id, (void*)empty, (void*)empty,
    (void*)empty, (void*)drawn_custom, (void*)drawn_width, (void*)drawn_draw,
    (void*)boom, (void*)boom, (void*)boom, (void*)boom, (void*)boom, (void*)boom, (void*)boom, (void*)boom,
};
static Item drawn_item = { drawn_vtable };

static void* const item_vtable[] = {
    (void*)item_name, (void*)item_id, (void*)item_label, (void*)item_value,
    (void*)item_sample, (void*)item_custom, (void*)item_width, (void*)item_draw,
    /* version 3+ slots must never be called */
    (void*)boom, (void*)boom, (void*)boom, (void*)boom, (void*)boom, (void*)boom, (void*)boom, (void*)boom,
};
static Item the_item = { item_vtable };

static int pl_version(const Plugin* p) { (void)p; return 1; }
static Item* pl_get_item(Plugin* p, int i) { (void)p; return i == 0 ? &the_item : i == 1 ? &drawn_item : NULL; }
static void pl_data(Plugin* p) { (void)p; }
static int pl_options(Plugin* p, void* h) { (void)p; (void)h; return 2; }
static const wchar* pl_info(Plugin* p, int i) { (void)p; return i == 0 ? (const wchar*)L"tm_v1 plugin" : (const wchar*)L""; }
static void pl_monitor(Plugin* p, const void* info) { (void)p; (void)info; }

static void* const plugin_vtable[] = {
    (void*)pl_version, (void*)pl_get_item, (void*)pl_data, (void*)pl_options,
    (void*)pl_info, (void*)pl_monitor,
    /* version 2+ slots */
    (void*)boom, (void*)boom, (void*)boom, (void*)boom, (void*)boom, (void*)boom, (void*)boom, (void*)boom, (void*)boom,
};
static Plugin the_plugin = { plugin_vtable };

__declspec(dllexport) Plugin* TMPluginGetInstance(void) { return &the_plugin; }
