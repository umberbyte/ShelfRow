//
//  ShelfRow-Bridging-Header.h
//  ShelfRow
//
//  macOS ships libarchive and the SDK lets apps link it, but the SDK carries no
//  header for it. These are the few functions ShelfRow calls, declared as in
//  libarchive 3.x's archive.h / archive_entry.h.
//

#ifndef ShelfRow_Bridging_Header_h
#define ShelfRow_Bridging_Header_h

#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

struct archive;
struct archive_entry;

struct archive * _Nullable archive_read_new(void);
int archive_read_support_filter_none(struct archive * _Nonnull);
int archive_read_support_format_rar(struct archive * _Nonnull);
int archive_read_support_format_rar5(struct archive * _Nonnull);
int archive_read_support_format_7zip(struct archive * _Nonnull);
int archive_read_support_format_zip(struct archive * _Nonnull);
int archive_read_open_filename(struct archive * _Nonnull, const char * _Nonnull filename, size_t block_size);
int archive_read_next_header(struct archive * _Nonnull, struct archive_entry * _Nullable * _Nonnull);
ssize_t archive_read_data(struct archive * _Nonnull, void * _Nonnull buffer, size_t length);
int archive_read_free(struct archive * _Nonnull);
const char * _Nullable archive_error_string(struct archive * _Nonnull);

const char * _Nullable archive_entry_pathname(struct archive_entry * _Nonnull);
const char * _Nullable archive_entry_pathname_utf8(struct archive_entry * _Nonnull);
mode_t archive_entry_filetype(struct archive_entry * _Nonnull);
int64_t archive_entry_size(struct archive_entry * _Nonnull);

#endif
