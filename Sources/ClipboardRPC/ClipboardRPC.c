#include "ClipboardRPC.h"
#include <curl/curl.h>
#include <stdio.h>
#include <string.h>

struct reply {
    uint8_t *bytes;
    size_t used, capacity;
    int success;
};

static size_t receive_body(char *data, size_t size, size_t count, void *context) {
    struct reply *r = context;
    size_t n = size * count;
    if (n > r->capacity - r->used) return 0;
    memcpy(r->bytes + r->used, data, n);
    r->used += n;
    return n;
}

static size_t receive_header(char *data, size_t size, size_t count, void *context) {
    size_t n = size * count;
    if (n >= 12 && !strncasecmp(data, "grpc-status:", 12)) {
        size_t i = 12;
        while (i < n && (data[i] == ' ' || data[i] == '\t')) i++;
        struct reply *r = context;
        r->success = i < n && data[i++] == '0';
        while (i < n && (data[i] == '\r' || data[i] == '\n')) i++;
        r->success = r->success && i == n;
    }
    return n;
}

int clipboard_call(uint16_t port, const char *token, int writing,
                   const uint8_t *request, size_t length, uint8_t *response, size_t capacity) {
    char url[160], auth[4096];
    snprintf(url, sizeof(url), "http://127.0.0.1:%u/android.emulation.control.EmulatorController/%sClipboard",
             port, writing ? "set" : "get");
    int written = snprintf(auth, sizeof(auth), "authorization: Bearer %s", token);
    if (written < 0 || (size_t)written >= sizeof(auth)) return -1;
    CURL *curl = curl_easy_init();
    if (!curl) return -1;
    struct reply result = {response, 0, capacity, 0};
    struct curl_slist *headers = NULL;
    const char *fields[] = {"content-type: application/grpc", "te: trailers", auth};
    int received = -1;
    long http = 0;
    for (int i = 0; i < 3; i++) {
        struct curl_slist *list = curl_slist_append(headers, fields[i]);
        if (!list) goto done;
        headers = list;
    }
#define OPTION(k,v) if (curl_easy_setopt(curl, CURLOPT_##k, v) != CURLE_OK) goto done
    OPTION(URL, url);
    OPTION(PROXY, "");
    OPTION(HTTP_VERSION, (long)CURL_HTTP_VERSION_2_PRIOR_KNOWLEDGE);
    OPTION(HTTPHEADER, headers);
    OPTION(NOSIGNAL, 1L);
    OPTION(TIMEOUT_MS, 4000L);
    OPTION(POSTFIELDSIZE, (long)length);
    OPTION(POSTFIELDS, request);
    OPTION(WRITEFUNCTION, receive_body);
    OPTION(WRITEDATA, &result);
    OPTION(HEADERFUNCTION, receive_header);
    OPTION(HEADERDATA, &result);
#undef OPTION
    if (curl_easy_perform(curl) == CURLE_OK && result.success &&
        curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, &http) == CURLE_OK && http == 200)
        received = (int)result.used;
done:
    curl_slist_free_all(headers);
    curl_easy_cleanup(curl);
    return received;
}
