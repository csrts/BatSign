//
//  MachOUtils.m
//  Feather
//
//  Created by samara on 12.06.2025.
//

#import "MachOUtils.h"

#define SDK_VERSION_26_0_0 0x1A0000
// Sanity cap: real fat binaries carry a handful of slices.
#define MAX_FAT_ARCHS 64

/// Maps `path` read/write. On success returns the mapping and fills
/// `outSize`/`outFd`; on failure returns NULL and fills `outError`.
static void *MapFileRW(const char *path, size_t *outSize, int *outFd, NSString **outError) {
	int fd = open(path, O_RDWR, 0600);
	if (fd < 0) {
		*outError = [NSString stringWithFormat:@"Failed to open %s: %s", path, strerror(errno)];
		return NULL;
	}
	struct stat s = {0};
	if (fstat(fd, &s) != 0) {
		*outError = [NSString stringWithFormat:@"Failed to stat %s: %s", path, strerror(errno)];
		close(fd);
		return NULL;
	}
	if (s.st_size < (off_t)sizeof(uint32_t)) {
		*outError = [NSString stringWithFormat:@"File too small %s", path];
		close(fd);
		return NULL;
	}
	void *map = mmap(NULL, (size_t)s.st_size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
	if (map == MAP_FAILED) {
		*outError = [NSString stringWithFormat:@"Failed to map %s: %s", path, strerror(errno)];
		close(fd);
		return NULL;
	}
	*outSize = (size_t)s.st_size;
	*outFd = fd;
	return map;
}

/// True when [offset, offset+length) lies entirely inside a file of `fileSize` bytes.
static inline BOOL RangeInFile(uint64_t offset, uint64_t length, size_t fileSize) {
	return offset <= (uint64_t)fileSize && length <= (uint64_t)fileSize - offset;
}

/// https://github.com/LiveContainer/LiveContainer/commit/3a029b6bb36c11cc05784a8840d41c7e46af1540
/// this is licensed under Apache-2.0, bundled when compiled.
NSString *LCPatchMachOFixupARM64eSlice(const char *path) {
	// Cheap pre-check: only fat binaries are ever patched, so everything else
	// (the vast majority of dylibs) is answered from 4 bytes, without mapping
	// the whole file read/write and syncing it back.
	{
		int probe = open(path, O_RDONLY);
		if (probe < 0) {
			return [NSString stringWithFormat:@"Failed to open %s: %s", path, strerror(errno)];
		}
		uint32_t probeMagic = 0;
		ssize_t got = pread(probe, &probeMagic, sizeof(probeMagic), 0);
		close(probe);
		if (got != (ssize_t)sizeof(probeMagic) || probeMagic != FAT_CIGAM) {
			return nil;
		}
	}

	size_t size = 0;
	int fd = -1;
	NSString *error = nil;
	void *map = MapFileRW(path, &size, &fd, &error);
	if (!map) {
		return error;
	}
	
	NSString *result = nil;
	uint32_t magic = *(uint32_t *)map;
	if (magic == FAT_CIGAM) {
		do {
			if (!RangeInFile(0, sizeof(struct fat_header), size)) {
				result = [NSString stringWithFormat:@"Truncated fat header %s", path];
				break;
			}
			// Find arm64e slice without CPU_SUBTYPE_LIB64
			struct fat_header *fatHeader = (struct fat_header *)map;
			uint32_t nfat = OSSwapInt32(fatHeader->nfat_arch);
			if (nfat > MAX_FAT_ARCHS ||
				!RangeInFile(sizeof(struct fat_header), (uint64_t)nfat * sizeof(struct fat_arch), size)) {
				result = [NSString stringWithFormat:@"Invalid fat arch table %s", path];
				break;
			}
			struct fat_arch *arch = (struct fat_arch *)((uint8_t *)map + sizeof(struct fat_header));
			for (uint32_t i = 0; i < nfat; i++, arch++) {
				if (OSSwapInt32(arch->cputype) == CPU_TYPE_ARM64 && OSSwapInt32(arch->cpusubtype) == CPU_SUBTYPE_ARM64E) {
					uint32_t offset = OSSwapInt32(arch->offset);
					if (!RangeInFile(offset, sizeof(struct mach_header_64), size)) {
						result = [NSString stringWithFormat:@"Slice %u out of bounds %s", i, path];
						break;
					}
					struct mach_header_64 *header = (struct mach_header_64 *)((uint8_t *)map + offset);
					header->cpusubtype |= CPU_SUBTYPE_LIB64;
					arch->cpusubtype = htonl(header->cpusubtype);
					break;
				}
			}
		} while (0);
	}
	
	msync(map, size, MS_SYNC);
	munmap(map, size);
	close(fd);
	return result;
}

static NSString *PatchMachOAtOffset(void *mapped, size_t fileSize, uint64_t offset, uint64_t sliceSize, uint32_t index) {
	if (!RangeInFile(offset, sizeof(struct mach_header_64), fileSize)) {
		return [NSString stringWithFormat:@"Slice %u: Invalid offset or truncated header", index];
	}
	// Clamp the slice to the file.
	if (sliceSize == 0 || !RangeInFile(offset, sliceSize, fileSize)) {
		sliceSize = (uint64_t)fileSize - offset;
	}
	
	uint8_t *base = (uint8_t *)mapped + offset;
	struct mach_header_64 *header = (struct mach_header_64 *)base;
	if (header->magic != MH_MAGIC_64) {
		return [NSString stringWithFormat:@"Slice %u: Unsupported or non-64-bit Mach-O", index];
	}
	
	uint64_t cmdOffset = sizeof(struct mach_header_64);
	for (uint32_t i = 0; i < header->ncmds; i++) {
		if (!RangeInFile(cmdOffset, sizeof(struct load_command), (size_t)sliceSize)) {
			return [NSString stringWithFormat:@"Slice %u: Load command exceeds file size", index];
		}
		struct load_command *cmd = (struct load_command *)(base + cmdOffset);
		if (cmd->cmdsize < sizeof(struct load_command) ||
			!RangeInFile(cmdOffset, cmd->cmdsize, (size_t)sliceSize)) {
			return [NSString stringWithFormat:@"Slice %u: Malformed load command", index];
		}
		
		if (cmd->cmd == LC_BUILD_VERSION) {
			if (cmd->cmdsize < sizeof(struct build_version_command)) {
				return [NSString stringWithFormat:@"Slice %u: Malformed LC_BUILD_VERSION", index];
			}
			struct build_version_command *bvc = (struct build_version_command *)cmd;
			bvc->sdk = SDK_VERSION_26_0_0;
			return [NSString stringWithFormat:@"Slice %u: Patched LC_BUILD_VERSION to SDK 26.0", index];
		}
		
		cmdOffset += cmd->cmdsize;
	}
	
	return [NSString stringWithFormat:@"Slice %u: LC_BUILD_VERSION not found", index];
}

NSString *LCPatchMachOForSDK26(const char *path) {
	size_t size = 0;
	int fd = -1;
	NSString *error = nil;
	void *map = MapFileRW(path, &size, &fd, &error);
	if (!map) {
		return error;
	}
	
	NSMutableString *result = [NSMutableString string];
	uint32_t magic = *(uint32_t *)map;
	
	if (magic == FAT_MAGIC || magic == FAT_CIGAM) {
		if (!RangeInFile(0, sizeof(struct fat_header), size)) {
			munmap(map, size);
			close(fd);
			return [NSString stringWithFormat:@"Truncated fat header %s", path];
		}
		struct fat_header *fat = (struct fat_header *)map;
		uint32_t nfat = OSSwapBigToHostInt32(fat->nfat_arch);
		if (nfat > MAX_FAT_ARCHS ||
			!RangeInFile(sizeof(struct fat_header), (uint64_t)nfat * sizeof(struct fat_arch), size)) {
			munmap(map, size);
			close(fd);
			return [NSString stringWithFormat:@"Invalid fat arch table %s", path];
		}
		struct fat_arch *archs = (struct fat_arch *)((uint8_t *)map + sizeof(struct fat_header));
		
		for (uint32_t i = 0; i < nfat; i++) {
			uint32_t offset = OSSwapBigToHostInt32(archs[i].offset);
			uint32_t sliceSize = OSSwapBigToHostInt32(archs[i].size);
			NSString *sliceResult = PatchMachOAtOffset(map, size, offset, sliceSize, i);
			[result appendFormat:@"%@\n", sliceResult];
		}
	} else if (magic == MH_MAGIC_64) {
		NSString *mainResult = PatchMachOAtOffset(map, size, 0, size, 0);
		[result appendFormat:@"%@\n", mainResult];
	} else {
		munmap(map, size);
		close(fd);
		return [NSString stringWithFormat:@"Unsupported binary format %s", path];
	}
	
	msync(map, size, MS_SYNC);
	munmap(map, size);
	close(fd);
	return result;
}
