#ifndef MASAR_CORE_H
#define MASAR_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct MasarStatus {
    int32_t link;         // 0 غير متصل، 1 يتصل، 2 متصل، 3 يعيد الاتصال
    int32_t motion;       // 0 لا شيء، 1 ثابت، 2 مسار، 3 عشوائي، 4 عصا تحكم
    bool has_position;
    bool paused;
    bool finished;
    int32_t error_code;
    double latitude;
    double longitude;
    double heading;
    double speed;         // متر/ثانية
    double travelled;     // متر
    double total;         // متر
    uint64_t acknowledged;
} MasarStatus;

void masar_string_free(char *s);
int32_t masar_pairing_check(const uint8_t *data, size_t len, char **err);
int32_t masar_configure(const char *pairing_file, const char *address, uint16_t port, char **err);
int32_t masar_connect(char **err);
int32_t masar_mount(int32_t kind, const char *directory, char **err);
int32_t masar_hold(double lat, double lon);
int32_t masar_route(const double *coordinates, size_t count, double speed, int32_t mode, bool natural);
int32_t masar_wander(double lat, double lon, double radius, double speed);
int32_t masar_joystick(double lat, double lon, double heading, double speed);
void masar_set_speed(double speed);
void masar_pause(bool paused);
int32_t masar_stop(char **err);
void masar_status(MasarStatus *out);
char *masar_pair_start(const char *name, const char *output, char **err);
int32_t masar_pair_status(char **text);
char *masar_log_read(void);
void masar_log_clear(void);
void masar_pair_cancel(void);

#endif
