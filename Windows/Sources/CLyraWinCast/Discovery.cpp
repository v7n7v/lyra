// mDNS discovery of Google Cast devices (_googlecast._tcp.local) with the Windows DNS-SD API.
#include "Net.hpp"
#include "CLyraWinCast.h"
#include <windns.h>
#include <memory>
#include <mutex>
#include <set>
#include <string>

namespace {

std::string Utf8(PCWSTR wide) {
    if (!wide) return std::string();
    int n = WideCharToMultiByte(CP_UTF8, 0, wide, -1, nullptr, 0, nullptr, nullptr);
    if (n <= 1) return std::string();
    std::string out((size_t)n - 1, '\0');
    WideCharToMultiByte(CP_UTF8, 0, wide, -1, &out[0], n, nullptr, nullptr);
    return out;
}

std::wstring Wide(const std::string &utf8) {
    int n = MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), -1, nullptr, 0);
    if (n <= 1) return std::wstring();
    std::wstring out((size_t)n - 1, L'\0');
    MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), -1, &out[0], n);
    return out;
}

// Shared by the browse request and every resolve it starts; the OS keeps raw pointers to the pieces, so the
// pieces are never destroyed while a callback could still run (a stopped browser just leaks its small state).
struct Shared {
    std::mutex mutex;
    bool stopped = false;
    LyraCastDiscoveryCallback callback = nullptr;
    void *context = nullptr;
    std::set<std::string> instances; // instance names with an outstanding resolve or a delivered device
};

struct ResolveContext {
    Shared *shared;
    std::string instance;
    DNS_SERVICE_CANCEL cancel = {};
};

void Deliver(Shared *shared, int event, const std::string &instance, const std::string &id, const std::string &name,
             const std::string &model, const std::string &host, uint16_t port) {
    std::lock_guard<std::mutex> lock(shared->mutex);
    if (shared->stopped || !shared->callback) return;
    shared->callback(shared->context, event, instance.c_str(), id.c_str(), name.c_str(), model.c_str(), host.c_str(), port);
}

VOID WINAPI ResolveComplete(DWORD status, PVOID context, PDNS_SERVICE_INSTANCE instance) {
    auto *rc = static_cast<ResolveContext *>(context);
    Shared *shared = rc->shared;
    std::string key = rc->instance;
    delete rc;
    if (status != ERROR_SUCCESS || !instance) {
        if (instance) DnsServiceFreeInstance(instance);
        return;
    }
    std::string id, name, model, host;
    for (DWORD i = 0; i < instance->dwPropertyCount; ++i) {
        std::string k = Utf8(instance->keys ? instance->keys[i] : nullptr);
        std::string v = Utf8(instance->values ? instance->values[i] : nullptr);
        if (k == "id") id = v;
        else if (k == "fn") name = v;
        else if (k == "md") model = v;
    }
    if (instance->ip4Address) {
        char ip[INET_ADDRSTRLEN] = {};
        IN_ADDR addr;
        addr.S_un.S_addr = *instance->ip4Address;
        inet_ntop(AF_INET, &addr, ip, sizeof(ip));
        host = ip;
    } else {
        host = Utf8(instance->pszHostName);
        while (!host.empty() && host.back() == '.') host.pop_back();
    }
    uint16_t port = instance->wPort;
    DnsServiceFreeInstance(instance);
    if (host.empty() || port == 0) return;
    Deliver(shared, LYRA_CAST_EVENT_ADDED, key, id, name, model, host, port);
}

VOID WINAPI BrowseComplete(DWORD status, PVOID context, PDNS_RECORD records) {
    auto *shared = static_cast<Shared *>(context);
    if (status != ERROR_SUCCESS) {
        if (records) DnsRecordListFree(records, DnsFreeRecordList);
        char text[64];
        snprintf(text, sizeof(text), "mDNS browse failed (error %lu)", (unsigned long)status);
        Deliver(shared, LYRA_CAST_EVENT_ERROR, "", "", text, "", "", 0);
        return;
    }
    for (PDNS_RECORDW r = reinterpret_cast<PDNS_RECORDW>(records); r; r = r->pNext) {
        if (r->wType != DNS_TYPE_PTR) continue;
        std::string instance = Utf8(r->Data.PTR.pNameHost);
        if (instance.empty()) continue;
        if (r->dwTtl == 0) {
            Deliver(shared, LYRA_CAST_EVENT_REMOVED, instance, "", "", "", "", 0);
            continue;
        }
        {
            std::lock_guard<std::mutex> lock(shared->mutex);
            if (shared->stopped) break;
        }
        auto *rc = new ResolveContext();
        rc->shared = shared;
        rc->instance = instance;
        std::wstring wideName = Wide(instance);
        DNS_SERVICE_RESOLVE_REQUEST request = {};
        request.Version = DNS_QUERY_REQUEST_VERSION1;
        request.InterfaceIndex = 0;
        request.QueryName = const_cast<PWSTR>(wideName.c_str());
        request.pResolveCompletionCallback = ResolveComplete;
        request.pQueryContext = rc;
        if (DnsServiceResolve(&request, &rc->cancel) != DNS_REQUEST_PENDING) delete rc;
    }
    if (records) DnsRecordListFree(records, DnsFreeRecordList);
}

} // namespace

struct LyraCastBrowser {
    Shared *shared = nullptr;
    DNS_SERVICE_CANCEL cancel = {};
    std::wstring query = L"_googlecast._tcp.local";
};

extern "C" {

LyraCastBrowser *lyra_cast_browse_start(LyraCastDiscoveryCallback callback, void *context, int *status) {
    auto *browser = new LyraCastBrowser();
    browser->shared = new Shared();
    browser->shared->callback = callback;
    browser->shared->context = context;

    DNS_SERVICE_BROWSE_REQUEST request = {};
    request.Version = DNS_QUERY_REQUEST_VERSION1;
    request.InterfaceIndex = 0;
    request.QueryName = browser->query.c_str();
    request.pBrowseCallback = BrowseComplete;
    request.pQueryContext = browser->shared;
    DNS_STATUS rc = DnsServiceBrowse(&request, &browser->cancel);
    if (rc != DNS_REQUEST_PENDING) {
        if (status) *status = (int)rc;
        delete browser->shared;
        delete browser;
        return nullptr;
    }
    if (status) *status = 0;
    return browser;
}

void lyra_cast_browse_stop(LyraCastBrowser *browser) {
    if (!browser) return;
    DnsServiceBrowseCancel(&browser->cancel);
    {
        // After this block no callback reaches the caller (a running one finishes first).
        std::lock_guard<std::mutex> lock(browser->shared->mutex);
        browser->shared->stopped = true;
        browser->shared->callback = nullptr;
    }
    // `shared` stays allocated: the OS may still call the completion routines with it.
    delete browser;
}

} // extern "C"
