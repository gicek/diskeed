#include "DriveHealth.h"
#include <IOKit/IOKitLib.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>

// Only request the health log. Controller identification is unnecessary.
bool readNVMeLog(uint32_t service, DriveLog *result) {
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    if (IOCreatePlugInInterfaceForService(service, kIONVMeSMARTUserClientTypeID,
        kIOCFPlugInInterfaceID, &plugin, &score) != kIOReturnSuccess || !plugin) return false;

    IONVMeSMARTInterface **smart = NULL;
    HRESULT status = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID), (LPVOID *)&smart);
    if (status != S_OK || !smart) {
        IODestroyPlugInInterface(plugin);
        return false;
    }

    NVMeSMARTData data = {0};
    IOReturn code = (*smart)->SMARTReadData(smart, &data);
    (*smart)->Release(smart);
    IODestroyPlugInInterface(plugin);
    if (code != kIOReturnSuccess) return false;
    *result = (DriveLog){
        .kelvin = data.TEMPERATURE, .warnings = data.CRITICAL_WARNING,
        .spare = data.AVAILABLE_SPARE, .used = data.PERCENTAGE_USED,
        .mediaErrors = data.MEDIA_ERRORS[0], .errorsValid = data.MEDIA_ERRORS[1] == 0,
        .writtenUnits = data.DATA_UNITS_WRITTEN[0], .writtenValid = data.DATA_UNITS_WRITTEN[1] == 0,
        .unsafeShutdowns = data.UNSAFE_SHUTDOWNS[0], .shutdownsValid = data.UNSAFE_SHUTDOWNS[1] == 0
    };
    return true;
}
