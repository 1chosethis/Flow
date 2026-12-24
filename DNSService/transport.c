#include "transport.h"
#include <curl/curl.h>
#include <string.h>
#include <unistd.h>
#include <pwd.h>
#include <grp.h>

// Only the temporary SystemConfiguration registration needs elevated privileges.
int dropPrivileges(void) {
    struct passwd *user = getpwnam("nobody");
    if (!user || !user->pw_uid || !user->pw_gid) return 0;
    uid_t uid = user->pw_uid;
    gid_t gid = user->pw_gid;
    return !setgroups(1, &gid) && !setgid(gid) && !setuid(uid)
        && getuid() == uid && geteuid() == uid && getegid() == gid;
}

static CURL *handles[12];
static struct curl_slist *headers;
int prepareHTTPS(void) {
    if (curl_global_init(CURL_GLOBAL_DEFAULT)) return 0;
    headers = curl_slist_append(NULL, "Accept: application/dns-message");
    if (!headers) return 0;
    headers = curl_slist_append(headers, "Content-Type: application/dns-message");
    return headers != NULL;
}
struct packet { uint8_t *bytes; size_t used; };
static size_t collect(char *input, size_t size, size_t n, void *ptr) {
    struct packet *p = ptr;
    if (!size || n > (65535 - p->used)/size) return 0;
    memcpy(p->bytes + p->used, input, size*n);
    p->used += size*n;
    return size*n;
}

// Exclusive worker IDs keep TLS connections reusable without sharing active handles.
int exchangeDNS(int worker, const char *endpoint, const char *bootstrap, const uint8_t *query, int count, int timeout_ms, uint8_t *result) {
    if (worker < 0 || worker >= 12 || timeout_ms < 100 || timeout_ms > 1400) return 0;
    CURL *c = handles[worker];
    if (!c) c = handles[worker] = curl_easy_init();
    if (!c) return 0;
    struct curl_slist *mapping = curl_slist_append(NULL, bootstrap);
    if (!mapping) return 0;
    struct packet p = {result,0};
    long code = 0;
    char *type = NULL;
    int length = 0;
#define SET(k,v) if (curl_easy_setopt(c, CURLOPT_##k, v) != CURLE_OK) goto done
    SET(URL, endpoint);
    SET(RESOLVE, mapping);
    SET(PROXY, "");
    SET(NOSIGNAL, 1L);
    SET(SSL_VERIFYPEER, 1L);
    SET(SSL_VERIFYHOST, 2L);
    SET(CONNECTTIMEOUT_MS, (long)(timeout_ms < 1000 ? timeout_ms : 1000));
    SET(TIMEOUT_MS, (long)timeout_ms);
    SET(HTTPHEADER, headers);
    SET(POSTFIELDSIZE, (long)count);
    SET(POSTFIELDS, query);
    SET(WRITEFUNCTION, collect);
    SET(WRITEDATA, &p);
    if (curl_easy_perform(c) == CURLE_OK &&
        !curl_easy_getinfo(c, CURLINFO_RESPONSE_CODE, &code) && code == 200 &&
        !curl_easy_getinfo(c, CURLINFO_CONTENT_TYPE, &type) && type &&
        !strcasecmp(type, "application/dns-message")) length = (int)p.used;
done:
    curl_easy_reset(c);
    curl_slist_free_all(mapping);
    return length;
}
