import { common } from '@kit.AbilityKit';
import { zlib } from '@kit.BasicServicesKit';
import { fileIo, fileUri, picker } from '@kit.CoreFileKit';

/// Manages HarmonyOS file-transfer storage, import, and export through
/// `DocumentViewPicker` without requesting restricted persistent permissions.
export class RustDeskFileTransfer {
  // Shared across EntryAbility and SessionAbility in the same process so a
  // directory granted in one window is accepted by file operations in another.
  private static grantedDownloadDir: string | null = null;
  private static readonly grantedRoots: Set<string> = new Set();

  async getDownloadDirectory(context: common.UIAbilityContext): Promise<string> {
    if (RustDeskFileTransfer.grantedDownloadDir !== null) {
      try {
        fileIo.listFileSync(RustDeskFileTransfer.grantedDownloadDir);
        return RustDeskFileTransfer.grantedDownloadDir;
      } catch (_) {
        RustDeskFileTransfer.grantedDownloadDir = null;
      }
    }
    const options = new picker.DocumentSaveOptions();
    options.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
    const uris = await new picker.DocumentViewPicker(context).save(options);
    if (uris.length === 0) {
      throw new Error('Application Download directory was not granted');
    }
    const path = this.normalizePath(new fileUri.FileUri(uris[0]).path);
    if (path.length === 0) {
      throw new Error('Application Download directory has no filesystem path');
    }
    fileIo.listFileSync(path);
    RustDeskFileTransfer.grantedDownloadDir = path;
    RustDeskFileTransfer.grantedRoots.add(path);
    return path;
  }

  async pickFolder(context: common.UIAbilityContext): Promise<Map<string, Object> | null> {
    const options = new picker.DocumentSelectOptions();
    options.selectMode = picker.DocumentSelectMode.FOLDER;
    options.maxSelectNumber = 1;
    const uris = await new picker.DocumentViewPicker(context).select(options);
    if (uris.length === 0) {
      return null;
    }
    const uri = new fileUri.FileUri(uris[0]);
    const path = this.normalizePath(uri.path);
    if (path.length === 0) {
      throw new Error('Selected folder has no filesystem path');
    }
    fileIo.listFileSync(path);
    RustDeskFileTransfer.grantedRoots.add(path);
    const result = new Map<string, Object>();
    result.set('path', path);
    result.set('name', uri.name.length > 0 ? uri.name : this.baseName(path));
    return result;
  }

  async pickImportFiles(context: common.UIAbilityContext): Promise<Array<Map<string, Object>>> {
    const options = new picker.DocumentSelectOptions();
    options.selectMode = picker.DocumentSelectMode.FILE;
    options.maxSelectNumber = 500;
    const uris = await new picker.DocumentViewPicker(context).select(options);
    const items: Array<Map<string, Object>> = [];
    for (const rawUri of uris) {
      const parsed = new fileUri.FileUri(rawUri);
      const name = parsed.name.length > 0 ? parsed.name : this.baseName(parsed.path);
      const entry = new Map<string, Object>();
      entry.set('uri', rawUri);
      entry.set('name', name);
      items.push(entry);
    }
    return items;
  }

  async importFile(
    context: common.UIAbilityContext,
    uri: string,
    destinationPath: string,
    overwrite: boolean,
  ): Promise<boolean> {
    if (uri.trim().length === 0) {
      throw new Error('The selected document URI is invalid');
    }
    const destination = this.normalizePath(destinationPath);
    if (!this.isPathAllowed(context, destination)) {
      throw new Error('The destination is outside allowed application storage');
    }
    const parent = this.dirName(destination);
    if (parent.length === 0 || !this.isDirectory(parent)) {
      throw new Error('The destination parent directory does not exist');
    }
    if (this.exists(destination)) {
      if (this.isDirectory(destination)) {
        throw new Error('The destination is an existing directory');
      }
      if (!overwrite) {
        throw new Error('The destination already exists');
      }
    }
    const tempPath = `${parent}/.rustdesk-import-${Date.now()}-${Math.floor(Math.random() * 1000000)}.tmp`;
    let srcFile: fileIo.File | null = null;
    let dstFile: fileIo.File | null = null;
    try {
      srcFile = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      dstFile = fileIo.openSync(
        tempPath,
        fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC,
      );
      fileIo.copyFileSync(srcFile.fd, dstFile.fd);
      fileIo.closeSync(dstFile);
      dstFile = null;
      fileIo.closeSync(srcFile);
      srcFile = null;
      if (this.exists(destination)) {
        if (!overwrite) {
          throw new Error('The destination already exists');
        }
        fileIo.unlinkSync(destination);
      }
      fileIo.renameSync(tempPath, destination);
      return true;
    } catch (error) {
      if (dstFile !== null) {
        try {
          fileIo.closeSync(dstFile);
        } catch (_) {
        }
      }
      if (srcFile !== null) {
        try {
          fileIo.closeSync(srcFile);
        } catch (_) {
        }
      }
      this.safeRemove(tempPath);
      throw error instanceof Error ? error : new Error(`${error}`);
    }
  }

  async pickImportDirectory(context: common.UIAbilityContext): Promise<Map<string, Object> | null> {
    const options = new picker.DocumentSelectOptions();
    options.selectMode = picker.DocumentSelectMode.FOLDER;
    options.maxSelectNumber = 1;
    const uris = await new picker.DocumentViewPicker(context).select(options);
    if (uris.length === 0) {
      return null;
    }
    const parsed = new fileUri.FileUri(uris[0]);
    const path = this.normalizePath(parsed.path);
    const name = parsed.name.length > 0 ? parsed.name : this.baseName(path);
    const result = new Map<string, Object>();
    result.set('uri', uris[0]);
    result.set('path', path);
    result.set('name', name);
    return result;
  }

  async importDirectory(
    context: common.UIAbilityContext,
    uri: string,
    destinationPath: string,
    overwrite: boolean,
  ): Promise<boolean> {
    if (uri.trim().length === 0) {
      throw new Error('The selected folder URI is invalid');
    }
    const source = this.normalizePath(new fileUri.FileUri(uri).path);
    if (source.length === 0 || !this.isDirectory(source)) {
      throw new Error('The selected folder is not readable');
    }
    const destination = this.normalizePath(destinationPath);
    if (!this.isPathAllowed(context, destination)) {
      throw new Error('The destination is outside allowed application storage');
    }
    if (destination === source || this.isWithin(source, destination)) {
      throw new Error('Cannot import a folder into itself');
    }
    const parent = this.dirName(destination);
    if (parent.length === 0 || !this.isDirectory(parent)) {
      throw new Error('The destination parent directory does not exist');
    }
    if (this.exists(destination)) {
      if (!this.isDirectory(destination) || !overwrite) {
        throw new Error('The destination already exists');
      }
    }
    const suffix = `${Date.now()}-${Math.floor(Math.random() * 1000000)}`;
    const tempDir = `${parent}/.rustdesk-import-dir-${suffix}.tmp`;
    const backupDir = `${parent}/.rustdesk-import-backup-${suffix}.tmp`;
    let movedToBackup = false;
    try {
      fileIo.mkdirSync(tempDir);
      this.copyDirectoryRecursive(source, tempDir);
      if (this.exists(destination)) {
        fileIo.renameSync(destination, backupDir);
        movedToBackup = true;
      }
      fileIo.renameSync(tempDir, destination);
      if (movedToBackup) {
        this.safeRemove(backupDir);
      }
      return true;
    } catch (error) {
      this.safeRemove(tempDir);
      if (movedToBackup && !this.exists(destination) && this.exists(backupDir)) {
        try {
          fileIo.renameSync(backupDir, destination);
        } catch (_) {
        }
      }
      throw error instanceof Error ? error : new Error(`${error}`);
    }
  }

  async exportFile(context: common.UIAbilityContext, sourcePath: string): Promise<boolean> {
    const source = this.normalizePath(sourcePath);
    if (!this.isPathAllowed(context, source) || !this.isRegularFile(source)) {
      throw new Error('The source file is outside allowed storage or does not exist');
    }
    const options = new picker.DocumentSaveOptions();
    options.newFileNames = [this.baseName(source)];
    const uris = await new picker.DocumentViewPicker(context).save(options);
    if (uris.length === 0) {
      return false;
    }
    this.copyFileToUri(source, uris[0]);
    return true;
  }

  async exportFiles(
    context: common.UIAbilityContext,
    rawPaths: Array<string>,
    archiveName: string,
  ): Promise<Map<string, Object>> {
    const validPaths: Array<string> = [];
    let failed = 0;
    for (const raw of rawPaths) {
      const normalized = this.normalizePath(raw);
      if (this.isPathAllowed(context, normalized) && this.exists(normalized)) {
        validPaths.push(normalized);
      } else {
        failed++;
      }
    }
    if (validPaths.length === 0) {
      return this.exportResult(0, failed);
    }
    if (validPaths.length === 1 && archiveName.trim().length === 0 && this.isRegularFile(validPaths[0])) {
      const exported = await this.exportFile(context, validPaths[0]);
      return this.exportResult(exported ? 1 : 0, failed);
    }
    const suffix = `${Date.now()}-${Math.floor(Math.random() * 1000000)}`;
    const stageDir = `${context.cacheDir}/rustdesk-export-${suffix}`;
    const zipPath = `${context.cacheDir}/rustdesk-export-${suffix}.zip`;
    const baseArchive = archiveName.trim().length > 0
      ? archiveName.trim()
      : (validPaths.length === 1 ? `${this.baseName(validPaths[0])}.zip` : `rustdesk-export-${Date.now()}.zip`);
    const fileName = baseArchive.toLowerCase().endsWith('.zip') ? baseArchive : `${baseArchive}.zip`;
    try {
      fileIo.mkdirSync(stageDir, true);
      let stagedFiles = 0;
      let stagedItems = 0;
      const usedNames: Set<string> = new Set();
      for (const source of validPaths) {
        const entryName = this.uniqueEntryName(this.baseName(source), usedNames);
        const target = `${stageDir}/${entryName}`;
        try {
          if (this.isRegularFile(source)) {
            fileIo.copyFileSync(source, target);
            stagedFiles++;
            stagedItems++;
          } else if (this.isDirectory(source)) {
            fileIo.mkdirSync(target, true);
            const copied = this.copyDirectoryRecursive(source, target);
            if (copied > 0) {
              stagedFiles += copied;
              stagedItems++;
            } else {
              this.safeRemove(target);
            }
          } else {
            failed++;
          }
        } catch (_) {
          failed++;
        }
      }
      if (stagedFiles === 0) {
        return this.exportResult(0, failed > 0 ? failed : 1);
      }
      await zlib.compressFile(stageDir, zipPath, {
        level: zlib.CompressLevel.COMPRESS_LEVEL_DEFAULT_COMPRESSION,
      });
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = [fileName];
      const uris = await new picker.DocumentViewPicker(context).save(options);
      if (uris.length === 0) {
        return this.exportResult(0, 0);
      }
      this.copyFileToUri(zipPath, uris[0]);
      return this.exportResult(stagedItems, failed);
    } finally {
      this.safeRemove(stageDir);
      this.safeRemove(zipPath);
    }
  }

  private exportResult(exported: number, failed: number): Map<string, Object> {
    const result = new Map<string, Object>();
    result.set('exported', exported);
    result.set('failed', failed);
    return result;
  }

  private copyFileToUri(sourcePath: string, destinationUri: string): void {
    let srcFile: fileIo.File | null = null;
    let dstFile: fileIo.File | null = null;
    try {
      srcFile = fileIo.openSync(sourcePath, fileIo.OpenMode.READ_ONLY);
      dstFile = fileIo.openSync(
        destinationUri,
        fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC,
      );
      fileIo.copyFileSync(srcFile.fd, dstFile.fd);
    } finally {
      if (dstFile !== null) {
        try {
          fileIo.closeSync(dstFile);
        } catch (_) {
        }
      }
      if (srcFile !== null) {
        try {
          fileIo.closeSync(srcFile);
        } catch (_) {
        }
      }
    }
  }

  private copyDirectoryRecursive(sourceDir: string, targetDir: string): number {
    let copiedFiles = 0;
    const entries = fileIo.listFileSync(sourceDir);
    for (const name of entries) {
      if (name === '.' || name === '..' || name.includes('/')) {
        continue;
      }
      const srcChild = `${sourceDir}/${name}`;
      const dstChild = `${targetDir}/${name}`;
      let stat: fileIo.Stat;
      try {
        stat = fileIo.statSync(srcChild);
      } catch (_) {
        continue;
      }
      if (stat.isDirectory()) {
        fileIo.mkdirSync(dstChild, true);
        copiedFiles += this.copyDirectoryRecursive(srcChild, dstChild);
      } else if (stat.isFile()) {
        fileIo.copyFileSync(srcChild, dstChild);
        copiedFiles++;
      }
    }
    return copiedFiles;
  }

  private uniqueEntryName(name: string, used: Set<string>): string {
    const safe = name.length > 0 ? name : 'item';
    if (!used.has(safe)) {
      used.add(safe);
      return safe;
    }
    const dot = safe.lastIndexOf('.');
    const stem = dot > 0 ? safe.substring(0, dot) : safe;
    const ext = dot > 0 ? safe.substring(dot) : '';
    let index = 1;
    while (true) {
      const candidate = `${stem}_${index}${ext}`;
      if (!used.has(candidate)) {
        used.add(candidate);
        return candidate;
      }
      index++;
    }
  }

  private isPathAllowed(context: common.UIAbilityContext, candidate: string): boolean {
    if (candidate.length === 0 || !candidate.startsWith('/')) {
      return false;
    }
    const parts = candidate.split('/');
    for (const part of parts) {
      if (part === '..') {
        return false;
      }
    }
    const filesDir = this.normalizePath(context.filesDir);
    if (filesDir.length > 0 && (candidate === filesDir || this.isWithin(filesDir, candidate))) {
      return true;
    }
    const cacheDir = this.normalizePath(context.cacheDir);
    if (cacheDir.length > 0 && (candidate === cacheDir || this.isWithin(cacheDir, candidate))) {
      return true;
    }
    let matched = false;
    RustDeskFileTransfer.grantedRoots.forEach((root: string): void => {
      if (candidate === root || this.isWithin(root, candidate)) {
        matched = true;
      }
    });
    return matched;
  }

  private isWithin(root: string, candidate: string): boolean {
    const prefix = root.endsWith('/') ? root : `${root}/`;
    return candidate.startsWith(prefix);
  }

  private normalizePath(raw: string): string {
    let trimmed = raw.trim();
    while (trimmed.length > 1 && trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  private baseName(path: string): string {
    const idx = path.lastIndexOf('/');
    return idx >= 0 ? path.substring(idx + 1) : path;
  }

  private dirName(path: string): string {
    const idx = path.lastIndexOf('/');
    return idx > 0 ? path.substring(0, idx) : '';
  }

  private exists(path: string): boolean {
    try {
      return fileIo.accessSync(path);
    } catch (_) {
      return false;
    }
  }

  private isDirectory(path: string): boolean {
    try {
      return fileIo.statSync(path).isDirectory();
    } catch (_) {
      return false;
    }
  }

  private isRegularFile(path: string): boolean {
    try {
      return fileIo.statSync(path).isFile();
    } catch (_) {
      return false;
    }
  }

  private safeRemove(path: string): void {
    try {
      if (!this.exists(path)) {
        return;
      }
      if (this.isDirectory(path)) {
        try {
          const entries = fileIo.listFileSync(path);
          for (const name of entries) {
            if (name === '.' || name === '..' || name.includes('/')) {
              continue;
            }
            this.safeRemove(`${path}/${name}`);
          }
        } catch (_) {
        }
        fileIo.rmdirSync(path);
      } else {
        fileIo.unlinkSync(path);
      }
    } catch (_) {
    }
  }
}
