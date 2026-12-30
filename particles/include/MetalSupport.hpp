#pragma once
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <filesystem>
#include <string>

using Buffer = id<MTLBuffer>;
using Texture = id<MTLTexture>;
using Command = id<MTLCommandBuffer>;

void require(bool ok, const std::string &message);
std::string readFile(const std::filesystem::path &path);
id<MTLLibrary> compileSource(id<MTLDevice> device, const std::string &source);
Buffer makeBuffer(id<MTLDevice> device, size_t bytes, MTLResourceOptions mode);
void finish(Command command);
