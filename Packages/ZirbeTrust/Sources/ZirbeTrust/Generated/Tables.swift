// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
// Written by zirbe-desktop's parity example with Unicode 18.0.0 data; rerun it instead of editing.

enum GeneratedTables {
    static let shortestEdited = 5

    static let unwrappedLevels = 5

    static let safeLinks = "safelinks.protection.outlook.com"

    static let brands = """
    DocuSign|docusign.com docusign.net
    Microsoft;Office 365;Outlook;SharePoint;OneDrive|microsoft.com office.com office365.com microsoft365.com microsoftonline.com sharepoint.com sharepointonline.com onedrive.com
    PayPal|paypal.com paypal.co.uk paypal.de
    Amazon|amazon.com amazon.co.uk amazon.ca amazon.de amazon.fr amazon.co.jp amazon.com.au amazon.es amazon.it amazon.nl amazon.se amazon.pl amazon.in amazon.sg amazon.ae amazon.sa amazon.eg amazon.com.mx amazon.com.br amazon.com.tr amazon.com.be
    Apple;iCloud|apple.com
    Netflix|netflix.com
    Wells Fargo|wellsfargo.com
    Chase|chase.com jpmorgan.com
    Bank of America|bankofamerica.com bofa.com
    FedEx|fedex.com
    UPS|ups.com
    USPS|usps.com usps.gov
    DHL|dhl.com dhl.de
    Norton|norton.com nortonlifelock.com
    McAfee|mcafee.com
    Geek Squad|geeksquad.com bestbuy.com
    Coinbase|coinbase.com
    Google|google.com
    Adobe|adobe.com adobesign.com echosign.com
    Dropbox|dropbox.com dropboxmail.com
    IRS|irs.gov
    Walmart|walmart.com
    Costco|costco.com
    AT&T|att.com
    Verizon|verizon.com verizonwireless.com
    Xfinity;Comcast|xfinity.com comcast.com
    Zelle|zellepay.com
    Venmo|venmo.com
    Cash App|cash.app square.com squareup.com
    Namecheap|namecheap.com
    GoDaddy|godaddy.com
    """

    static let freeMail = """
    gmail.com
    googlemail.com
    outlook.com
    hotmail.com
    live.com
    msn.com
    yahoo.com
    ymail.com
    aol.com
    icloud.com
    me.com
    mac.com
    proton.me
    protonmail.com
    pm.me
    gmx.com
    gmx.net
    gmx.de
    web.de
    mail.com
    zoho.com
    yandex.com
    yandex.ru
    fastmail.com
    hey.com
    tutanota.com
    tuta.io
    qq.com
    163.com
    126.com
    att.net
    comcast.net
    verizon.net
    sbcglobal.net
    bellsouth.net
    cox.net
    charter.net
    earthlink.net
    """

    static let sharedHosts = """
    docs.google.com
    drive.google.com
    sites.google.com
    forms.gle
    storage.googleapis.com
    firebasestorage.googleapis.com
    forms.office.com
    onedrive.live.com
    1drv.ms
    sharepoint.com
    s3.amazonaws.com
    dropbox.com
    dl.dropboxusercontent.com
    box.com
    wetransfer.com
    we.tl
    canva.com
    notion.site
    ipfs.io
    raw.githubusercontent.com
    gist.github.com
    bit.ly
    t.co
    tinyurl.com
    ow.ly
    is.gd
    buff.ly
    rebrand.ly
    lnkd.in
    cutt.ly
    shorturl.at
    """

    static let clickTrackers = """
    safelinks.protection.outlook.com
    sendgrid.net
    list-manage.com
    mailchi.mp
    mandrillapp.com
    mailgun.org
    hubspotlinks.com
    hs-email.click
    exacttarget.com
    mlsend.com
    klclick.com
    klclick1.com
    rs6.net
    cmail19.com
    cmail20.com
    createsend1.com
    sparkpostmail.com
    mjt.lu
    awstrack.me
    brevo.com
    sendibt3.com
    links.iterable.com
    customeriomail.com
    bnc.lt
    app.link
    """

    static let trackingParameters = """
    fbclid
    gclid
    dclid
    gbraid
    wbraid
    msclkid
    yclid
    igshid
    mc_cid
    mc_eid
    _hsenc
    _hsmi
    mkt_tok
    oly_anon_id
    oly_enc_id
    vero_id
    """

    static let wordpressFolders = """
    wp-admin
    wp-content
    wp-includes
    """

    static let formatRanges = """
    00AD 00AD
    0600 0605
    061C 061C
    06DD 06DD
    070F 070F
    180E 180E
    200B 200F
    202A 202E
    2060 2064
    2066 206F
    FEFF FEFF
    FFF9 FFFB
    110BD 110BD
    110CD 110CD
    1BCA0 1BCA3
    1D173 1D17A
    E0001 E0001
    E0020 E007F
    """

    static let replyPrefixes = """
    antw
    odp
    ynt
    rif
    re
    aw
    sv
    vs
    """

    static let forwardPrefixes = """
    fwd
    fw
    wg
    """

    static let publicSuffixReason = "That would trust everyone at a public suffix."

    static let freeMailReason = "That would trust everyone with a free mail account; add the address instead."

    static let sharedHostReason = "Anyone can publish there, so it can't be approved."

    static let forwarderReason = "It forwards to other sites, so approving it would approve them all."
}
