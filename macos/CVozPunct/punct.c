#include "onnxruntime_c_api.h"
#include "VozPunct.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <stdint.h>

#define HASH_BITS 20
#define HASH_SIZE (1 << HASH_BITS)
#define SEG 200
#define MAX_LEN 200

typedef struct Entry {
    const char* key;
    int id;
    struct Entry* next;
} Entry;

static const OrtApi* g_api;
static OrtEnv* g_env;
static OrtSession* g_session;
static OrtMemoryInfo* g_mem;
static OrtAllocator* g_alloc;
static char* g_tokens_buf;
static char** g_id2token;
static int g_token_count;
static char* g_puncts[8];
static int g_punct_count;
static int g_unk_id;
static int g_underscore_id;
static int g_dot_id;
static int g_comma_id;
static int g_quest_id;
static char g_input0[64];
static char g_input1[64];
static char g_output0[64];
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static int g_ready;
static char g_error[512];

static Entry** g_table;

static uint32_t fnv1a(const char* s) {
    uint32_t h = 2166136261u;
    while (*s) {
        h ^= (unsigned char)*s++;
        h *= 16777619u;
    }
    return h;
}

static void map_put(const char* key, int id) {
    uint32_t h = fnv1a(key) & (HASH_SIZE - 1);
    Entry* e = malloc(sizeof(Entry));
    e->key = key;
    e->id = id;
    e->next = g_table[h];
    g_table[h] = e;
}

static int map_get(const char* key) {
    uint32_t h = fnv1a(key) & (HASH_SIZE - 1);
    for (Entry* e = g_table[h]; e; e = e->next) {
        if (strcmp(e->key, key) == 0) return e->id;
    }
    return g_unk_id;
}

static int set_error(const char* where, OrtStatus* st) {
    snprintf(g_error, sizeof(g_error), "%s: %s", where, g_api->GetErrorMessage(st));
    g_api->ReleaseStatus(st);
    return -1;
}

static int build_index(const char* tokens, const char* puncts, const char* unk) {
    g_tokens_buf = strdup(tokens);
    if (!g_tokens_buf) return -1;

    int count = 1;
    for (const char* p = g_tokens_buf; *p; p++) {
        if (*p == '|') count++;
    }
    g_id2token = calloc(count, sizeof(char*));
    g_table = calloc(HASH_SIZE, sizeof(Entry*));
    if (!g_id2token || !g_table) return -1;

    int i = 0;
    char* p = g_tokens_buf;
    while (i < count) {
        g_id2token[i] = p;
        char* bar = strchr(p, '|');
        if (!bar) {
            i++;
            break;
        }
        *bar = '\0';
        p = bar + 1;
        i++;
    }
    g_token_count = count;
    for (int k = 0; k < count; k++) {
        map_put(g_id2token[k], k);
    }

    g_unk_id = map_get(unk);
    g_punct_count = 0;
    char* pcopy = strdup(puncts);
    char* q = pcopy;
    while (q && *q && g_punct_count < 8) {
        g_puncts[g_punct_count] = q;
        char* bar = strchr(q, '|');
        if (bar) {
            *bar = '\0';
            q = bar + 1;
        } else {
            q = NULL;
        }
        g_punct_count++;
    }
    g_underscore_id = -1;
    g_dot_id = -1;
    g_comma_id = -1;
    g_quest_id = -1;
    for (int k = 0; k < g_punct_count; k++) {
        if (strcmp(g_puncts[k], "_") == 0) g_underscore_id = k;
        if (strcmp(g_puncts[k], "。") == 0) g_dot_id = k;
        if (strcmp(g_puncts[k], "，") == 0) g_comma_id = k;
        if (strcmp(g_puncts[k], "？") == 0) g_quest_id = k;
    }
    return 0;
}

static int init_session(const char* model_path) {
    g_api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    if (!g_api) return -1;
    OrtStatus* st = g_api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "voxstone_punct", &g_env);
    if (st) return set_error("CreateEnv", st);
    OrtSessionOptions* opts = NULL;
    st = g_api->CreateSessionOptions(&opts);
    if (st) return set_error("CreateSessionOptions", st);
    g_api->SetSessionGraphOptimizationLevel(opts, ORT_ENABLE_ALL);
    st = g_api->CreateSession(g_env, model_path, opts, &g_session);
    if (st) return set_error("CreateSession", st);
    g_api->ReleaseSessionOptions(opts);
    st = g_api->GetAllocatorWithDefaultOptions(&g_alloc);
    if (st) return set_error("GetAllocator", st);
    st = g_api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &g_mem);
    if (st) return set_error("CreateCpuMemoryInfo", st);

    OrtModelMetadata* meta = NULL;
    st = g_api->SessionGetModelMetadata(g_session, &meta);
    if (st) return set_error("GetModelMetadata", st);
    char* tokens = NULL;
    char* puncts = NULL;
    char* unk = NULL;
    g_api->ModelMetadataLookupCustomMetadataMap(meta, g_alloc, "tokens", &tokens);
    g_api->ModelMetadataLookupCustomMetadataMap(meta, g_alloc, "punctuations", &puncts);
    g_api->ModelMetadataLookupCustomMetadataMap(meta, g_alloc, "unk_symbol", &unk);
    if (!tokens || !puncts || !unk) return -1;
    if (build_index(tokens, puncts, unk) != 0) return -1;

    char* name = NULL;
    g_api->SessionGetInputName(g_session, 0, g_alloc, &name);
    snprintf(g_input0, sizeof(g_input0), "%s", name);
    g_api->AllocatorFree(g_alloc, name);
    g_api->SessionGetInputName(g_session, 1, g_alloc, &name);
    snprintf(g_input1, sizeof(g_input1), "%s", name);
    g_api->AllocatorFree(g_alloc, name);
    g_api->SessionGetOutputName(g_session, 0, g_alloc, &name);
    snprintf(g_output0, sizeof(g_output0), "%s", name);
    g_api->AllocatorFree(g_alloc, name);

    g_ready = 1;
    return 0;
}

static int utf8_len(unsigned char c) {
    if (c < 0x80) return 1;
    if ((c & 0xE0) == 0xC0) return 2;
    if ((c & 0xF0) == 0xE0) return 3;
    if ((c & 0xF8) == 0xF0) return 4;
    return 1;
}

typedef struct {
    int* ids;
    char** tokens;
    int count;
    int cap;
} IdList;

static void ids_push(IdList* l, int id, const char* start, int len) {
    if (l->count == l->cap) {
        l->cap = l->cap ? l->cap * 2 : 128;
        l->ids = realloc(l->ids, (size_t)l->cap * sizeof(int));
        l->tokens = realloc(l->tokens, (size_t)l->cap * sizeof(char*));
    }
    char* t = malloc((size_t)len + 1);
    memcpy(t, start, (size_t)len);
    t[len] = '\0';
    l->ids[l->count] = id;
    l->tokens[l->count] = t;
    l->count++;
}

static int lookup_char(const char* start, int len) {
    char buf[8] = {0};
    if (len > 7) return g_unk_id;
    memcpy(buf, start, (size_t)len);
    return map_get(buf);
}

/* 复刻模型训练时的切词：连续汉字逐字，连续 ASCII 作为整体 */
static void tokenize(const char* text, IdList* out) {
    const char* p = text;
    while (*p) {
        while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
        if (!*p) break;

        const char* start = p;
        int prev_wide = -1;
        const char* group_start = p;
        while (*p && *p != ' ' && *p != '\t' && *p != '\n' && *p != '\r') {
            int len = utf8_len((unsigned char)*p);
            int wide = len > 1;
            if (prev_wide != -1 && wide != prev_wide) {
                /* 结束上一组 */
                if (prev_wide) {
                    const char* q = group_start;
                    while (q < p) {
                        int l = utf8_len((unsigned char)*q);
                        ids_push(out, lookup_char(q, l), q, l);
                        q += l;
                    }
                } else {
                    char buf[256];
                    int n = (int)(p - group_start);
                    if (n > 255) n = 255;
                    memcpy(buf, group_start, (size_t)n);
                    buf[n] = '\0';
                    ids_push(out, map_get(buf), buf, n);
                }
                group_start = p;
            }
            prev_wide = wide;
            p += len;
        }
        if (p > group_start) {
            if (prev_wide) {
                const char* q = group_start;
                while (q < p) {
                    int l = utf8_len((unsigned char)*q);
                    ids_push(out, lookup_char(q, l), q, l);
                    q += l;
                }
            } else {
                char buf[256];
                int n = (int)(p - group_start);
                if (n > 255) n = 255;
                memcpy(buf, group_start, (size_t)n);
                buf[n] = '\0';
                ids_push(out, map_get(buf), buf, n);
            }
        }
        (void)start;
    }
}

static int run_segment(const int* ids, int n, int* classes) {
    int64_t shape_ids[2] = {1, n};
    int32_t length = n;
    int64_t shape_len[1] = {1};
    OrtValue* v_ids = NULL;
    OrtValue* v_len = NULL;
    OrtValue* output = NULL;

    OrtStatus* st = g_api->CreateTensorWithDataAsOrtValue(
        g_mem, (void*)ids, (size_t)n * sizeof(int), shape_ids, 2,
        ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32, &v_ids);
    if (st) return set_error("CreateTensor ids", st);
    st = g_api->CreateTensorWithDataAsOrtValue(
        g_mem, &length, sizeof(int32_t), shape_len, 1,
        ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32, &v_len);
    if (st) {
        g_api->ReleaseValue(v_ids);
        return set_error("CreateTensor len", st);
    }

    const char* input_names[2] = {g_input0, g_input1};
    const OrtValue* inputs[2] = {v_ids, v_len};
    const char* output_names[1] = {g_output0};
    st = g_api->Run(g_session, NULL, input_names, inputs, 2, output_names, 1, &output);
    g_api->ReleaseValue(v_ids);
    g_api->ReleaseValue(v_len);
    if (st) return set_error("Run", st);

    OrtTensorTypeAndShapeInfo* info = NULL;
    st = g_api->GetTensorTypeAndShape(output, &info);
    if (st) {
        g_api->ReleaseValue(output);
        return set_error("GetTensorTypeAndShape", st);
    }
    size_t dims = 0;
    g_api->GetDimensionsCount(info, &dims);
    int64_t shape[4] = {0};
    g_api->GetDimensions(info, shape, dims);
    long long total = 1;
    for (size_t i = 0; i < dims; i++) total *= shape[i];
    int classes_count = (dims >= 1) ? (int)shape[dims - 1] : 0;
    float* data = NULL;
    g_api->GetTensorMutableData(output, (void**)&data);
    if (!data || classes_count <= 0) {
        g_api->ReleaseTensorTypeAndShapeInfo(info);
        g_api->ReleaseValue(output);
        return -1;
    }
    for (int i = 0; i < n; i++) {
        int best = 0;
        float bestv = data[i * classes_count];
        for (int c = 1; c < classes_count; c++) {
            float v = data[i * classes_count + c];
            if (v > bestv) {
                bestv = v;
                best = c;
            }
        }
        classes[i] = best;
    }
    g_api->ReleaseTensorTypeAndShapeInfo(info);
    g_api->ReleaseValue(output);
    return 0;
}

static char* assemble(char* const* tokens, const int* classes, int n, int punct_len) {
    size_t cap = (size_t)n * 8 + 32;
    char* out = malloc(cap);
    size_t used = 0;
    int prev_ascii = 0;
    for (int i = 0; i < punct_len && i < n; i++) {
        const char* tok = tokens[i];
        int ascii = tok[0] && utf8_len((unsigned char)tok[0]) == 1;
        if (used > 0 && prev_ascii && ascii && used + 1 < cap) {
            out[used++] = ' ';
        }
        size_t tlen = strlen(tok);
        if (used + tlen + 8 >= cap) {
            cap = (cap + tlen) * 2;
            out = realloc(out, cap);
        }
        memcpy(out + used, tok, tlen);
        used += tlen;
        int p = classes[i];
        if (p != g_underscore_id && p >= 0 && p < g_punct_count) {
            const char* mark = g_puncts[p];
            size_t mlen = strlen(mark);
            if (used + mlen + 1 >= cap) {
                cap = (cap + mlen) * 2;
                out = realloc(out, cap);
            }
            memcpy(out + used, mark, mlen);
            used += mlen;
        }
        prev_ascii = ascii;
    }
    out[used] = '\0';
    return out;
}

static char* add_punct_locked(const char* text) {
    IdList ids = {0};
    tokenize(text, &ids);
    if (ids.count == 0) {
        free(ids.ids);
        free(ids.tokens);
        return strdup(text);
    }

    int* result = malloc((size_t)ids.count * sizeof(int));
    int result_len = 0;
    int last = -1;
    int num_segments = (ids.count + SEG - 1) / SEG;

    for (int i = 0; i < num_segments; i++) {
        int this_start = i * SEG;
        int this_end = this_start + SEG;
        if (this_end > ids.count) this_end = ids.count;
        if (last != -1) this_start = last;
        int n = this_end - this_start;
        if (n <= 0) break;

        int* classes = calloc((size_t)n, sizeof(int));
        if (run_segment(ids.ids + this_start, n, classes) != 0) {
            free(classes);
            for (int j = 0; j < ids.count; j++) free(ids.tokens[j]);
            free(ids.tokens);
            free(ids.ids);
            free(result);
            return NULL;
        }

        int dot_index = -1;
        int comma_index = -1;
        for (int k = n - 1; k > 1; k--) {
            if (g_dot_id >= 0 && (classes[k] == g_dot_id || classes[k] == g_quest_id)) {
                dot_index = k;
                break;
            }
            if (comma_index == -1 && g_comma_id >= 0 && classes[k] == g_comma_id) {
                comma_index = k;
            }
        }
        if (dot_index == -1 && n >= MAX_LEN && comma_index != -1) {
            dot_index = comma_index;
            classes[dot_index] = g_dot_id;
        }
        if (dot_index == -1) {
            if (last == -1) last = this_start;
            if (i == num_segments - 1) dot_index = n - 1;
        } else {
            last = this_start + dot_index + 1;
        }
        if (dot_index != -1) {
            memcpy(result + result_len, classes, (size_t)(dot_index + 1) * sizeof(int));
            result_len += dot_index + 1;
        }
        free(classes);
    }

    char* out = assemble(ids.tokens, result, ids.count, result_len);
    free(result);
    free(ids.ids);
    for (int i = 0; i < ids.count; i++) free(ids.tokens[i]);
    free(ids.tokens);
    return out;
}

/* 对外接口：首次调用时加载模型；返回 malloc 字符串，失败返回 NULL */
char* voz_punct_add(const char* model_path, const char* text) {
    pthread_mutex_lock(&g_lock);
    if (!g_ready) {
        if (init_session(model_path) != 0) {
            pthread_mutex_unlock(&g_lock);
            return NULL;
        }
    }
    char* out = add_punct_locked(text);
    pthread_mutex_unlock(&g_lock);
    return out;
}

void voz_punct_free(char* s) {
    free(s);
}

void voz_punct_shutdown(void) {
    pthread_mutex_lock(&g_lock);
    if (g_session) {
        g_api->ReleaseSession(g_session);
        g_session = NULL;
    }
    if (g_mem) {
        g_api->ReleaseMemoryInfo(g_mem);
        g_mem = NULL;
    }
    if (g_env) {
        g_api->ReleaseEnv(g_env);
        g_env = NULL;
    }
    g_ready = 0;
    pthread_mutex_unlock(&g_lock);
}

const char* voz_punct_error(void) {
    return g_error;
}
