// Run on a trusted server behind the APPLE binding, never in the browser or audio extension.
// Inject @apple/app-store-server-library and DER roots from Apple's PKI in the private deployment.
import {bundle} from './catalog.mjs'

export function appleSandbox(sdk,roots,credentials) {
  if (!Array.isArray(roots) || !roots.length) throw new Error('no Apple roots')
  const env = sdk.Environment.SANDBOX
  const client = new sdk.AppStoreServerAPIClient(credentials.key,credentials.keyId,
    credentials.issuerId,bundle,env)
  const verifier = new sdk.SignedDataVerifier(roots,true,env,bundle)
  return {
    async verifiedTransaction(id) {
      if (!/^[0-9]{6,32}$/.test(id)) throw new Error('invalid id')
      const result = await client.getTransactionInfo(id)
      if (!result.signedTransactionInfo) throw new Error('missing receipt')
      return verifier.verifyAndDecodeTransaction(result.signedTransactionInfo)
    }
  }
}
