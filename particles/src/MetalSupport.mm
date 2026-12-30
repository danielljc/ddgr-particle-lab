#include "MetalSupport.hpp"
#include <fstream>
#include <stdexcept>

namespace fs = std::filesystem;
void require(bool ok, const std::string &message) {
    if (!ok) {
        throw std::runtime_error(message);
    }
}
std::string readFile(const fs::path &path) {
    std::ifstream file(path);
    require(file.good(), "cannot open " + path.string());
    return std::string(std::istreambuf_iterator<char>(file), {});
}
id<MTLLibrary> compileSource(id<MTLDevice> device, const std::string &source) {
    NSError *error = nil;
    MTLCompileOptions *options = [MTLCompileOptions new];
    options.mathMode = MTLMathModeSafe;
    auto library = [device newLibraryWithSource:@(source.c_str()) options:options error:&error];
    if (!library) {
        throw std::runtime_error(error.localizedDescription.UTF8String);
    }
    return library;
}
Buffer makeBuffer(id<MTLDevice> device, size_t bytes, MTLResourceOptions mode) {
    Buffer buffer = [device newBufferWithLength:bytes
                                        options:mode | MTLResourceHazardTrackingModeTracked];
    require(buffer != nil, "buffer allocation failed");
    return buffer;
}
void finish(Command command) {
    require(command != nil, "missing command buffer");
    [command commit];
    [command waitUntilCompleted];
    if (command.status != MTLCommandBufferStatusCompleted) {
        throw std::runtime_error(command.error.localizedDescription.UTF8String ?: "command failed");
    }
}
