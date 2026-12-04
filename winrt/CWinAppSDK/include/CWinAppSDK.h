#pragma once

#include <wtypesbase.h>
#include <minwindef.h>
#include <winnt.h>
#include <combaseapi.h>
#include <roapi.h>
#include <winstring.h>
#include <stdlib.h>

// Copied from the Microsoft.WindowsAppSDK package by winrt/generate.ps1.
#include "MddBootstrap.h"
#include "WindowsAppSDK-VersionInfo.h"

// The version tag as a variable, since Swift only imports numeric and plain string macros.
static PCWSTR WINDOWSAPPSDK_RELEASE_VERSION_TAG_SWIFT = WINDOWSAPPSDK_RELEASE_VERSION_TAG_W;
