#include <stdint.h>
int prepareHTTPS(void);
int exchangeDNS(int worker, const char *endpoint, const char *bootstrap, const uint8_t *query, int count, int timeout_ms, uint8_t *result);
int dropPrivileges(void);
