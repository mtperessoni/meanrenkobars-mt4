//+------------------------------------------------------------------+
//|                                        MeanRenkoBuilderQuiet.mq4 |
//| MeanRenkoBuilder for unattended test runs: identical code, with   |
//| messages written to the journal instead of an Alert popup.        |
//+------------------------------------------------------------------+
#property strict
#property indicator_separate_window
#property indicator_height  28
#property indicator_minimum 0
#property indicator_maximum 1
#property indicator_buffers 0
#define MR_QUIET
#include "MeanRenkoBuilder.mq4"
