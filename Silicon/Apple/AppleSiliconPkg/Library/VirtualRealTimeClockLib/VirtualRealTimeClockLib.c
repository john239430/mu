/** @file
 *
 *  Implement dummy EFI RealTimeClock runtime services.
 *
 *  Copyright (c), 2018, Andrei Warkentin <andrey.warkentin@gmail.com>
 *  Copyright (c) Microsoft Corporation. All rights reserved.
 *
 *  This program and the accompanying materials
 *  are licensed and made available under the terms and conditions of the BSD
 *License which accompanies this distribution.  The full text of the license may
 *be found at http://opensource.org/licenses/bsd-license.php
 *
 *  THE PROGRAM IS DISTRIBUTED UNDER THE BSD LICENSE ON AN "AS IS" BASIS,
 *  WITHOUT WARRANTIES OR REPRESENTATIONS OF ANY KIND, EITHER EXPRESS OR
 *IMPLIED.
 *
 **/

#include <PiDxe.h>

#include <Library/AppleDTLib.h>
#include <Library/ArmGenericTimerCounterLib.h>
#include <Library/BaseLib.h>
#include <Library/DebugLib.h>
#include <Library/HobLib.h>
#include <Library/IoLib.h>
#include <Library/PcdLib.h>
#include <Library/RealTimeClockLib.h>
#include <Library/TimeBaseLib.h>
#include <Library/TimerLib.h>
#include <Library/UefiBootServicesTableLib.h>
#include <Library/UefiRuntimeServicesTableLib.h>
#include <Guid/EventGroup.h>

STATIC EFI_TIME BaseTime;

//
// Wall clock from the host. aura (the hypervisor this firmware runs under) appends
// "aura.rtc=<seconds>@<counter>" to the boot arguments' command line: the host's local wall-clock
// time, as seconds since 1970 read as if it were UTC, and the physical counter (CNTPCT) it read at
// the same moment. GetTime then reports that time plus the counter's progress since. Without the
// argument the clock keeps its old uptime-only behaviour. Local time, because Windows reads the
// RTC as local time unless told otherwise (RealTimeIsUniversal).
//
STATIC BOOLEAN mWallClock;
STATIC UINT64  mWallMsAtZero; // wall-clock milliseconds when the counter read 0

//
// Windows reads the RTC once, at boot, and then keeps time with the virtual counter, which aura
// holds back by the time the guest spends waiting in the hypervisor (disk I/O above all), so its
// clock falls minutes behind during a boot. The base is therefore also published, as the volatile
// variable AuraWallMsAtZero (UINT64, runtime access), for a Windows driver (agx16clk.sys) that
// recomputes the time from it and the physical counter, which aura leaves alone.
//
STATIC EFI_GUID  mAuraClockGuid = { 0x9a5f2c1e, 0x4b7d, 0x4e3a, { 0x8f, 0x61, 0x2d, 0x0c, 0x5b, 0x93, 0xa1, 0x47 } };

STATIC
VOID
EFIAPI
PublishWallClock (
  IN EFI_EVENT  Event,
  IN VOID       *Context
  )
{
  UINT64      Ms = mWallMsAtZero;
  EFI_STATUS  Status;

  Status = gRT->SetVariable (
                  L"AuraWallMsAtZero",
                  &mAuraClockGuid,
                  EFI_VARIABLE_BOOTSERVICE_ACCESS | EFI_VARIABLE_RUNTIME_ACCESS,
                  sizeof (Ms),
                  &Ms
                  );
  DEBUG ((DEBUG_INFO, "VirtualRealTimeClockLib: AuraWallMsAtZero=%lu: %r\n", Ms, Status));
  gBS->CloseEvent (Event);
}

STATIC
BOOLEAN
ParseAuraRtc (
  IN  CONST CHAR8  *Line,
  IN  UINTN        Max,
  OUT UINT64       *Seconds,
  OUT UINT64       *Ticks
  )
{
  STATIC CONST CHAR8  Key[] = "aura.rtc=";
  UINTN               I;
  UINTN               K;
  UINTN               P;
  UINTN               Digits;
  UINT64              S;
  UINT64              T;
  UINT64              V;
  CHAR8               C;

  for (I = 0; I < Max && Line[I] != '\0'; I++) {
    for (K = 0; Key[K] != '\0' && I + K < Max && Line[I + K] == Key[K]; K++) {
    }

    if (Key[K] != '\0') {
      continue;
    }

    P = I + K;
    S = 0;
    for (Digits = 0; P < Max && Line[P] >= '0' && Line[P] <= '9'; P++, Digits++) {
      S = S * 10 + (UINT64)(Line[P] - '0');
    }

    if ((Digits == 0) || (P >= Max) || (Line[P] != '@')) {
      return FALSE;
    }

    T = 0;
    for (P++, Digits = 0; P < Max; P++, Digits++) {
      C = Line[P];
      if ((C >= '0') && (C <= '9')) {
        V = (UINT64)(C - '0');
      } else if ((C >= 'a') && (C <= 'f')) {
        V = (UINT64)(C - 'a' + 10);
      } else if ((C >= 'A') && (C <= 'F')) {
        V = (UINT64)(C - 'A' + 10);
      } else {
        break;
      }

      T = (T << 4) | V;
    }

    if (Digits == 0) {
      return FALSE;
    }

    *Seconds = S;
    *Ticks   = T;
    return TRUE;
  }

  return FALSE;
}

STATIC
UINT64
CounterMs (
  IN UINT32  Freq
  )
{
  UINT64  Ticks = GetPerformanceCounter ();

  return (Ticks / Freq) * 1000 + ((Ticks % Freq) * 1000) / Freq;
}

/**
Returns the current time and date information, and the time-keeping capabilities
of the virtual RTC.

For simplicity, this LibGetTime does not report Years/Months, instead it will
only report current Day, Hours, Minutes and Seconds starting from the begining
of CPU up-time. Otherwise, a more complex logic will be required to account for
leap years and days/month differences.

@param  Time                  A pointer to storage to receive a snapshot of the
current time.
@param  Capabilities          An optional pointer to a buffer to receive the
real time clock device's capabilities.

@retval EFI_SUCCESS           The operation completed successfully.
@retval EFI_INVALID_PARAMETER Time is NULL.
@retval EFI_DEVICE_ERROR      The time could not be retrieved due to hardware
error.

**/
EFI_STATUS
EFIAPI
LibGetTime(OUT EFI_TIME *Time, OUT EFI_TIME_CAPABILITIES *Capabilities)
{
  UINT32 Freq = ArmGenericTimerGetTimerFreq();

  if (Time == NULL) {
    return EFI_INVALID_PARAMETER;
  }

  //
  // Depend on ARM generic timer to report date/time relative to the
  // start of CPU timer counting where date and time will always
  // be relative to the date/time 1/1/1900 00H:00M:00S
  //

  ASSERT(Freq != 0);
  if (Freq == 0) {
    return EFI_DEVICE_ERROR;
  }

  if (Capabilities) {
    Capabilities->Accuracy   = 0;
    Capabilities->Resolution = Freq;
    Capabilities->SetsToZero = FALSE;
  }

  if (mWallClock) {
    UINT64 NowMs = mWallMsAtZero + CounterMs (Freq);

    EpochToEfiTime ((UINTN)(NowMs / 1000), Time);
    Time->Nanosecond = (UINT32)(NowMs % 1000) * 1000000;
    Time->TimeZone   = EFI_UNSPECIFIED_TIMEZONE;
    Time->Daylight   = 0;
    return EFI_SUCCESS;
  }

  UINT64 ElapsedSeconds = GetPerformanceCounter() / Freq;

  //
  // Don't report Year/Month since Leap Year logic is not implemented. This
  // should be fine since the sole purpose of this special implementation is to
  // be used for relative time measurement. e.g. Windows Boot Manager.
  //

  Time->Year  = BaseTime.Year;
  Time->Month = BaseTime.Month;

  const UINT64 SECONDS_PER_DAY = 24 * 60 * 60;
  Time->Day                    = (ElapsedSeconds / SECONDS_PER_DAY);
  ElapsedSeconds %= SECONDS_PER_DAY;

  const UINT64 SECONDS_PER_HOUR = 60 * 60;
  Time->Hour                    = (ElapsedSeconds / SECONDS_PER_HOUR);
  ElapsedSeconds %= SECONDS_PER_HOUR;

  const UINT64 SECONDS_PER_MINUTE = 60;
  Time->Minute                    = (ElapsedSeconds / SECONDS_PER_MINUTE);
  ElapsedSeconds %= SECONDS_PER_MINUTE;

  Time->Second = ElapsedSeconds;

  //
  // Not required to report in our special case
  //

  Time->Nanosecond = 0;
  Time->TimeZone   = 0;
  Time->Daylight   = 0;

  return EFI_SUCCESS;
}

/**
Sets the current local time and date information.

@param  Time                  A pointer to the current time.

@retval EFI_SUCCESS           The operation completed successfully.
@retval EFI_INVALID_PARAMETER A time field is out of range.
@retval EFI_DEVICE_ERROR      The time could not be set due due to hardware
error.

**/
EFI_STATUS
EFIAPI
LibSetTime(IN EFI_TIME *Time)
{
  UINT32 Freq = ArmGenericTimerGetTimerFreq();

  //
  // Without a wall clock from the host the virtual clock is read-only. With one, a new time holds
  // until the next boot (nothing here persists; the host supplies the time again at each boot).
  //
  if (!mWallClock || (Freq == 0)) {
    return EFI_UNSUPPORTED;
  }

  if ((Time == NULL) || !IsTimeValid (Time)) {
    return EFI_INVALID_PARAMETER;
  }

  mWallMsAtZero = (UINT64)EfiTimeToEpoch (Time) * 1000 + Time->Nanosecond / 1000000 - CounterMs (Freq);
  return EFI_SUCCESS;
}

/**
Returns the current wakeup alarm clock setting.

@param  Enabled               Indicates if the alarm is currently enabled or
disabled.
@param  Pending               Indicates if the alarm signal is pending and
requires acknowledgement.
@param  Time                  The current alarm setting.

@retval EFI_SUCCESS           The alarm settings were returned.
@retval EFI_INVALID_PARAMETER Any parameter is NULL.
@retval EFI_DEVICE_ERROR      The wakeup time could not be retrieved due to a
hardware error.

**/
EFI_STATUS
EFIAPI
LibGetWakeupTime(OUT BOOLEAN *Enabled, OUT BOOLEAN *Pending, OUT EFI_TIME *Time)
{
  return EFI_UNSUPPORTED;
}

/**
Sets the system wakeup alarm clock time.

@param  Enabled               Enable or disable the wakeup alarm.
@param  Time                  If Enable is TRUE, the time to set the wakeup
alarm for.

@retval EFI_SUCCESS           If Enable is TRUE, then the wakeup alarm was
enabled. If Enable is FALSE, then the wakeup alarm was disabled.
@retval EFI_INVALID_PARAMETER A time field is out of range.
@retval EFI_DEVICE_ERROR      The wakeup time could not be set due to a hardware
error.
@retval EFI_UNSUPPORTED       A wakeup timer is not supported on this platform.

**/
EFI_STATUS
EFIAPI
LibSetWakeupTime(IN BOOLEAN Enabled, OUT EFI_TIME *Time)
{
  return EFI_UNSUPPORTED;
}

/**
This is the declaration of an EFI image entry point. This can be the entry point
to an application written to this specification, an EFI boot service driver, or
an EFI runtime driver.

@param  ImageHandle           Handle that identifies the loaded image.
@param  SystemTable           System Table for this image.

@retval EFI_SUCCESS           The operation completed successfully.

**/
EFI_STATUS
EFIAPI
LibRtcInitialize(IN EFI_HANDLE ImageHandle, IN EFI_SYSTEM_TABLE *SystemTable)
{
  CONST struct boot_args  *BootArgs;
  UINTN                   Max;
  UINT64                  Seconds;
  UINT64                  Ticks;
  UINT32                  Freq;

  BaseTime.Year  = 2019;
  BaseTime.Month = 1;

  BootArgs = (CONST struct boot_args *)(UINTN)FixedPcdGet64 (PcdBootArgsPointer);
  Freq     = ArmGenericTimerGetTimerFreq ();
  if ((BootArgs == NULL) || (Freq == 0)) {
    return EFI_SUCCESS;
  }

  //
  // The command line follows devtree_size directly: offset 108 in iBoot's boot_args. The union in
  // AppleDTLib.h's struct boot_args starts 4 bytes later, at its 8-byte alignment, so its
  // rvN.cmdline would miss the first four characters (its later members do line up, because the
  // real layout pads after the command line). Seen on J715: "aura.rtc=" read as ".rtc=".
  //
  Max = (BootArgs->revision >= 3) ? CMDLINE_LENGTH_RV3 :
        (BootArgs->revision == 2) ? CMDLINE_LENGTH_RV2 : CMDLINE_LENGTH_RV1;
  if (ParseAuraRtc ((CONST CHAR8 *)&BootArgs->devtree_size + sizeof (BootArgs->devtree_size), Max, &Seconds, &Ticks)) {
    UINT64 TicksMs = (Ticks / Freq) * 1000 + ((Ticks % Freq) * 1000) / Freq;

    if (Seconds * 1000 > TicksMs) {
      EFI_EVENT  Event;

      mWallMsAtZero = Seconds * 1000 - TicksMs;
      mWallClock    = TRUE;
      gBS->CreateEventEx (EVT_NOTIFY_SIGNAL, TPL_CALLBACK, PublishWallClock, NULL, &gEfiEventReadyToBootGuid, &Event);
      DEBUG ((DEBUG_INFO, "VirtualRealTimeClockLib: wall clock from aura.rtc=%lu@%lx\n", Seconds, Ticks));
    }
  }

  return EFI_SUCCESS;
}

/**
Fixup internal data so that EFI can be call in virtual mode.
Call the passed in Child Notify event and convert any pointers in
lib to virtual mode.

@param[in]    Event   The Event that is being processed
@param[in]    Context Event Context
**/
VOID EFIAPI LibRtcVirtualNotifyEvent(IN EFI_EVENT Event, IN VOID *Context)
{
  return;
}