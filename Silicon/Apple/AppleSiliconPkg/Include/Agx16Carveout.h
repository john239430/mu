/** @file
  The agx16 GPU carve-out (windows-boot-air DESIGN-DWM.md, stage D2).

  One physically contiguous range of RAM that the OS never manages. agx16kmd.sys reports it to
  Windows as the M4 GPU's memory-space segment: the GPU maps memory only in 16 KiB pages, so
  dxgkrnl's 4 KiB system pages cannot back the surfaces the desktop compositor (DWM) shares with
  the GPU. MemoryInitPeiLib (T8132) reserves the range; SimpleFbDxe publishes it at ReadyToBoot as
  the volatile UEFI variable AgxGpuCarveout (runtime access, AuraFramebuffer's vendor GUID). aura's
  run profile reserves the same range (reserved_memory "agx16-gpu-carveout"), so the hypervisor
  keeps out of it too.

  Copyright (c) 2026 windows-boot-air contributors
  SPDX-License-Identifier: MIT
**/

#ifndef AGX16_CARVEOUT_H_
#define AGX16_CARVEOUT_H_

#include <Base.h>

#define AGX16_CARVEOUT_BASE  0x10400000000ULL  // 16 GiB into J715 RAM (0x100_0000_0000..)
#define AGX16_CARVEOUT_SIZE  0x40000000U       // 1 GiB

// The GUID HOB MemoryInitPeiLib builds when the range is reserved (its data: AGX16_CARVEOUT_INFO).
#define AGX16_CARVEOUT_HOB_GUID \
  { 0x6a1c3f52, 0x8e0d, 0x4b7a, { 0x9c, 0x21, 0x5e, 0x4f, 0x80, 0x37, 0xb6, 0x1d } }

typedef struct {
  UINT64    Base; // physical address
  UINT64    Size; // bytes
} AGX16_CARVEOUT_INFO;

#endif
