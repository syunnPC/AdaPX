// SPDX-License-Identifier: Apache-2.0

#ifndef ADAPX_GC_H
#define ADAPX_GC_H

#include <stdint.h>

typedef struct {
  void *value;
  uint32_t base_index;
} AdapxGCRoot;

typedef struct AdapxGCFrame {
  struct AdapxGCFrame *previous;
  uint32_t count;
  uint64_t statepoint_id;
  AdapxGCRoot roots[];
} AdapxGCFrame;

/* The collector visits its process's frames during the statepoint call.
   Base indices are frame-local. UINT32_MAX identifies a pinned root.
   Update every slot whose pointer moves, including interior pointers. */
extern AdapxGCFrame *__adapx_gc_root_chain;

#endif
